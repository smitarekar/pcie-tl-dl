import sys
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent))
from svgdiagram import Diagram

d = Diagram(1080, 900, "pcie-tl-dl: pcie_ep_top module hierarchy",
            "phase 1 -- spec + block diagram only, no RTL yet")

top = d.container(30, 80, 1020, 590, "pcie_ep_top")

tl = d.container(60, 120, 960, 200, "TRANSACTION LAYER -- fixed 32-bit DW")
tl_boxes = []
tl_names = ["tl_requester", "tl_completer", "tl_rx_dispatch", "tag_table",
            "tlp_format", "tlp_parse", "ecrc_gen / ecrc_chk", "cfg_space"]
for i, name in enumerate(tl_names):
    col, row = i % 4, i // 4
    b = d.box(90 + col*230, 160 + row*80, 200, 55, name, "blue", fontsize=11)
    tl_boxes.append(b)

gb = d.container(60, 340, 960, 90, "GEARBOX -- DW <-> DATA_W (only place both widths are visible)")
g1 = d.box(300, 370, 220, 50, "dw_to_stream", "gray", fontsize=11)
g2 = d.box(560, 370, 220, 50, "stream_to_dw", "gray", fontsize=11)

dl = d.container(60, 450, 960, 200, "DATA LINK LAYER -- parameterized DATA_W (8 / 16 / 32)")
dl_names = ["dl_tx", "dl_rx", "replay_buffer", "fc_credits",
            "dllp_tx", "dllp_rx", "crc32 (LCRC)", "crc16 (DLLP)"]
for i, name in enumerate(dl_names):
    col, row = i % 4, i // 4
    d.box(90 + col*230, 490 + row*80, 200, 55, name, "green", fontsize=11)

plport = d.box(140, 700, 860, 60,
    "DL-to-PL byte stream: pl_tx/rx_data / valid / ready / sop / eop / is_dllp / empty  --  width DATA_W",
    "yellow", fontsize=11)

e = d.edge
e([(540, tl["y"]+tl["h"]), (540, gb["y"])], color="#333", width=2)
e([(540, gb["y"]+gb["h"]), (540, dl["y"])], color="#333", width=2)
e([(540, top["y"]+top["h"]), plport["n"]], color="#d79b00", width=2)

d.text(60, 775, "External ports not drawn as boxes: TL request/completion port to a host-side "
                "requester, BAR0 memory port, config-space port -- see README section 4 for signal tables.",
       fontsize=10, color="#666666")

legend_y = d.legend([
    ("blue", "Transaction Layer -- 32-bit DW, PCIe header/Length/BE granularity"),
    ("gray", "Gearbox -- the only modules that see both DW and DATA_W; carry no protocol knowledge"),
    ("green", "Data Link Layer -- DATA_W, byte-oriented: framing, sequence numbers, LCRC"),
    ("yellow", "DL-to-PL byte-stream port -- sideband framing stands in for the out-of-scope PHY's 8b/10b symbols"),
], 60, 805, row_h=18)

d.write("block_diagram.svg")
