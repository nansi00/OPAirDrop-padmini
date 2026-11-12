#!/usr/bin/env python3
"""[port-3a-diag] Patch dp_tx.c in the WSL driver tree.

Adds two runtime module params plus bounded instrumentation to the PAS
passthru TCL TX path:

  passthru_dp_tx_trace   (0644, default 0) - bounded per-frame trace of
    submit / peer lookup / host drop / completion
  passthru_dp_tx_peer_id (0644, default 0) - unicast assist: resolve the
    WMA-created target peer by RA and pass peer_id into
    dp_tx_send_msdu_single so TCL metadata becomes peer-based instead
    of vdev-based.

Idempotent: refuses to run twice (checks for PASSTHRUTX marker).
"""
import re
import sys

PATH = "/opt/build-official/wlan/qca-wifi-host-cmn/dp/wifi3.0/dp_tx.c"
BACKUP = PATH + ".bak-port3a"

src = open(PATH, encoding="utf-8").read()

if "PASSTHRUTX" in src:
    print("already patched, aborting")
    sys.exit(1)

open(BACKUP, "w", encoding="utf-8").write(src)

# ---------------------------------------------------------------- 1. params
anchor1 = '#include "qdf_module.h"\n'
assert src.count(anchor1) == 1, "anchor1 not unique"
params_block = anchor1 + """
#if defined(DRIVER_PASSTHRU_MODE)
#include <linux/module.h>
/* [port-3a-diag] PAS passthru TCL TX diagnostics and peer assist. */
static bool passthru_dp_tx_trace;
module_param(passthru_dp_tx_trace, bool, 0644);
MODULE_PARM_DESC(passthru_dp_tx_trace, "Diagnostic: PAS passthru TCL TX trace");

static bool passthru_dp_tx_peer_id;
module_param(passthru_dp_tx_peer_id, bool, 0644);
MODULE_PARM_DESC(passthru_dp_tx_peer_id, "PAS passthru TCL TX unicast peer_id assist");

static atomic64_t opas_dp_tx_submit;
static atomic64_t opas_dp_tx_submit_traced;
static atomic64_t opas_dp_tx_host_drop;
static atomic64_t opas_dp_tx_peer_hit;
static atomic64_t opas_dp_tx_peer_miss;
static atomic64_t opas_dp_tx_comp;
#endif /* DRIVER_PASSTHRU_MODE */
"""
src = src.replace(anchor1, params_block, 1)

# ------------------------------------------------- 2. dp_tx_send_passthru
m = re.search(
    r"qdf_nbuf_t dp_tx_send_passthru\(struct cdp_soc_t \*soc_hdl, uint8_t vdev_id,\n"
    r"\t\t\t       qdf_nbuf_t nbuf\)\n"
    r"\{.*?\n\}\n",
    src,
    re.S,
)
assert m, "dp_tx_send_passthru not found"

new_fn = """qdf_nbuf_t dp_tx_send_passthru(struct cdp_soc_t *soc_hdl, uint8_t vdev_id,
			       qdf_nbuf_t nbuf)
{
	struct dp_soc *soc = cdp_soc_t_to_dp_soc(soc_hdl);
	uint16_t peer_id = HTT_INVALID_PEER;
	struct dp_tx_msdu_info_s msdu_info = {0};
	struct dp_vdev *vdev = NULL;
	uint16_t rtlen;
	uint8_t *fc_p;
	bool trace_now;

	if (qdf_unlikely(vdev_id >= MAX_VDEV_CNT))
		return nbuf;

	/*
	 * dp_vdev_get_ref_by_id does does a atomic operation avoid using it
	 * on per packet path.
	 *
	 * As in this path vdev memory is already protected with netdev
	 * tx lock
	 */
	vdev = soc->vdev_id_map[vdev_id];
	if (qdf_unlikely(!vdev))
		return nbuf;

	dp_tx_set_metadata_passthru(vdev, nbuf, &msdu_info);
	dp_tx_get_queue(vdev, nbuf, &msdu_info.tx_queue);

	/* Update protocol stats */
	dp_tx_update_proto_stats(vdev, nbuf, msdu_info.tx_queue.desc_pool_id,
				 TX_RECV_FROM_STACK);

	/* Get driver ingress timestamp */
	dp_tx_get_driver_ingress_ts(vdev, &msdu_info, nbuf);

	rtlen = qdf_nbuf_get_radiotap_len(nbuf);
	trace_now = READ_ONCE(passthru_dp_tx_trace) &&
		    atomic64_read(&opas_dp_tx_submit_traced) < 64;

	/*
	 * Pull the radiotap header before enqueueing the frame to TCL.
	 */
	qdf_nbuf_pull_head(nbuf, rtlen);
	atomic64_inc(&opas_dp_tx_submit);

	if (trace_now) {
		atomic64_inc(&opas_dp_tx_submit_traced);
		fc_p = qdf_nbuf_data(nbuf);
		pr_info("PASSTHRUTX: submit vdev=%u len=%u rtlen=%u fc=%02x%02x ra=%pM ta=%pM uni=%u ftype=%u tid=%u\\n",
			vdev->vdev_id, (uint32_t)qdf_nbuf_len(nbuf), rtlen,
			fc_p[0], fc_p[1], fc_p + 4, fc_p + 10,
			msdu_info.is_unicast, msdu_info.frame_type,
			msdu_info.tid);
	}

	/* [port-3a] Unicast data to the WMA-created target peer: give TCL
	 * peer-based metadata instead of vdev-based, so firmware does not
	 * depend on an AST entry for the destination that nothing on this
	 * path ever programs.
	 */
	if (READ_ONCE(passthru_dp_tx_peer_id) && msdu_info.is_unicast &&
	    qdf_nbuf_len(nbuf) >= 24) {
		struct dp_peer *peer;
		struct dp_txrx_peer *txrx_peer;
		uint8_t *ra = qdf_nbuf_data(nbuf) + 4;

		peer = dp_peer_find_hash_find(soc, ra, 0, vdev->vdev_id,
					      DP_MOD_ID_TX);
		if (peer) {
			txrx_peer = dp_get_txrx_peer(peer);
			if (txrx_peer &&
			    txrx_peer->peer_id != HTT_INVALID_PEER) {
				peer_id = txrx_peer->peer_id;
				atomic64_inc(&opas_dp_tx_peer_hit);
				if (trace_now)
					pr_info("PASSTHRUTX: peer hit ra=%pM peer_id=%u\\n",
						ra, peer_id);
			}
			dp_peer_unref_delete(peer, DP_MOD_ID_TX);
		}
		if (peer_id == HTT_INVALID_PEER) {
			atomic64_inc(&opas_dp_tx_peer_miss);
			if (trace_now)
				pr_info("PASSTHRUTX: peer miss ra=%pM\\n", ra);
		}
	}

	nbuf = dp_tx_send_msdu_single(vdev, nbuf, &msdu_info, peer_id, NULL);

	if (nbuf) {
		atomic64_inc(&opas_dp_tx_host_drop);
		if (trace_now)
			pr_info("PASSTHRUTX: host drop len=%u\\n",
				(uint32_t)qdf_nbuf_len(nbuf));
	}

	return nbuf;
}
"""
src = src[: m.start()] + new_fn + src[m.end():]

# --------------------------------------- 3. drop_code trace in msdu_single
anchor3 = "fail_return:\n\tdp_tx_get_tid(vdev, nbuf, msdu_info);\n"
assert src.count(anchor3) == 1, "anchor3 not unique: %d" % src.count(anchor3)
trace3 = """fail_return:
#if defined(DRIVER_PASSTHRU_MODE)
	if (qdf_unlikely(READ_ONCE(passthru_dp_tx_trace) &&
			 vdev->opmode == wlan_op_mode_passthru))
		pr_info("PASSTHRUTX: host drop code=%d vdev=%u tid=%u len=%u\\n",
			(int)drop_code, vdev->vdev_id, tid,
			(uint32_t)qdf_nbuf_len(nbuf));
#endif
	dp_tx_get_tid(vdev, nbuf, msdu_info);
"""
src = src.replace(anchor3, trace3, 1)

# ------------------------------------- 4. completion trace (passthru comp)
fn4 = re.search(
    r"void dp_tx_comp_process_tx_status_passthru\(struct dp_soc \*soc,\n"
    r"\t\t\t\t\t   struct dp_tx_desc_s \*tx_desc,\n"
    r"\t\t\t\t\t   struct hal_tx_completion_status \*ts,\n"
    r"\t\t\t\t\t   struct dp_txrx_peer \*txrx_peer,\n"
    r"\t\t\t\t\t   uint8_t ring_id\)\n"
    r"\{.*?\n\}\n",
    src,
    re.S,
)
assert fn4, "passthru comp fn not found"
body = fn4.group(0)
anchor4 = "\tlength = dp_tx_get_pkt_len(tx_desc);\n\n\tdp_status = dp_tx_hw_to_qdf(ts->status);\n"
assert body.count(anchor4) == 1, "anchor4 not unique in comp fn: %d" % body.count(anchor4)
trace4 = anchor4 + """
	if (READ_ONCE(passthru_dp_tx_trace) &&
	    atomic64_inc_return(&opas_dp_tx_comp) <= 64)
		pr_info("PASSTHRUTX: comp vdev=%u status=%u tid=%u peer_id=%u len=%u\\n",
			tx_desc->vdev_id, ts->status, ts->tid, ts->peer_id,
			length);
"""
src = src.replace(fn4.group(0), body.replace(anchor4, trace4, 1), 1)

open(PATH, "w", encoding="utf-8").write(src)
print("patched OK:", PATH)
print("backup:", BACKUP)
