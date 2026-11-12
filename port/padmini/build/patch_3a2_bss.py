#!/usr/bin/env python3
"""[port-3a-diag2] Second-round patch: route unicast passthru TX via the
vdev BSS peer, whose TQM queues provably transmit (multicast completes
through it while the NAN data peer never schedules).

Adds passthru_dp_tx_bss_peer (0644, default 0) to dp_tx.c on top of the
3a diagnostic patch. Idempotent via marker check.
"""
import sys

PATH = "/opt/build-official/wlan/qca-wifi-host-cmn/dp/wifi3.0/dp_tx.c"
BACKUP = PATH + ".bak-port3a2"

src = open(PATH, encoding="utf-8").read()

if "passthru_dp_tx_bss_peer" in src:
    print("already patched, aborting")
    sys.exit(1)

open(BACKUP, "w", encoding="utf-8").write(src)

# 1. declare the param next to the existing 3a params
anchor1 = """static bool passthru_dp_tx_peer_id;
module_param(passthru_dp_tx_peer_id, bool, 0644);
MODULE_PARM_DESC(passthru_dp_tx_peer_id, "PAS passthru TCL TX unicast peer_id assist");
"""
assert src.count(anchor1) == 1, "anchor1"
src = src.replace(anchor1, anchor1 + """
static bool passthru_dp_tx_bss_peer;
module_param(passthru_dp_tx_bss_peer, bool, 0644);
MODULE_PARM_DESC(passthru_dp_tx_bss_peer, "PAS passthru TCL TX route unicast via vdev BSS peer");
""", 1)

# 2. in dp_tx_send_passthru, override peer_id with the BSS peer before submit
anchor2 = "\tnbuf = dp_tx_send_msdu_single(vdev, nbuf, &msdu_info, peer_id, NULL);\n\n\tif (nbuf) {"
assert src.count(anchor2) == 1, "anchor2 count=%d" % src.count(anchor2)
insert = """	/* [port-3a2] BSS-peer override: multicast provably transmits through
	 * the vdev BSS peer while the NAN data peer's TQM queues never
	 * schedule. Route unicast raw frames through the BSS peer too; the
	 * raw MPDU carries the real RA, the peer only picks the TQM queue.
	 */
	if (READ_ONCE(passthru_dp_tx_bss_peer) && msdu_info.is_unicast) {
		struct dp_peer *bss_peer;
		struct dp_txrx_peer *btp;

		peer_id = HTT_INVALID_PEER;
		qdf_spin_lock_bh(&vdev->peer_list_lock);
		TAILQ_FOREACH(bss_peer, &vdev->peer_list, peer_list_elem) {
			btp = dp_get_txrx_peer(bss_peer);
			if (btp && btp->bss_peer &&
			    btp->peer_id != HTT_INVALID_PEER) {
				peer_id = btp->peer_id;
				break;
			}
		}
		qdf_spin_unlock_bh(&vdev->peer_list_lock);
		if (trace_now)
			pr_info("PASSTHRUTX: bss route peer_id=%u ra=%pM\\n",
				peer_id, qdf_nbuf_data(nbuf) + 4);
		atomic64_inc(peer_id != HTT_INVALID_PEER ?
			     &opas_dp_tx_peer_hit : &opas_dp_tx_peer_miss);
	}

""" + anchor2
src = src.replace(anchor2, insert, 1)

open(PATH, "w", encoding="utf-8").write(src)
print("patched OK:", PATH)
