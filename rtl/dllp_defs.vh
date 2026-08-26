// DLLP kind encoding used by dllp_format/dllp_parse.
// Type-byte values match README.md "DLLP format" (resolved against the
// PCIe Base Spec DLLP type table). VC0 only, so the low 3 bits of every
// type byte are always zero.
`define DLLP_ACK          4'd0
`define DLLP_NAK          4'd1
`define DLLP_INITFC1_P    4'd2
`define DLLP_INITFC1_NP   4'd3
`define DLLP_INITFC1_CPL  4'd4
`define DLLP_INITFC2_P    4'd5
`define DLLP_INITFC2_NP   4'd6
`define DLLP_INITFC2_CPL  4'd7
`define DLLP_UPDATEFC_P   4'd8
`define DLLP_UPDATEFC_NP  4'd9
`define DLLP_UPDATEFC_CPL 4'd10

`define DLLP_TYPE_ACK          8'h00
`define DLLP_TYPE_NAK          8'h10
`define DLLP_TYPE_INITFC1_P    8'h40
`define DLLP_TYPE_INITFC1_NP   8'h50
`define DLLP_TYPE_INITFC1_CPL  8'h60
`define DLLP_TYPE_INITFC2_P    8'hC0
`define DLLP_TYPE_INITFC2_NP   8'hD0
`define DLLP_TYPE_INITFC2_CPL  8'hE0
`define DLLP_TYPE_UPDATEFC_P   8'h80
`define DLLP_TYPE_UPDATEFC_NP  8'h90
`define DLLP_TYPE_UPDATEFC_CPL 8'hA0
