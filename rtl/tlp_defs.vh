// TLP kind encoding used by tlp_format/tlp_parse.
//
// Extends the req_type table in README.md ("State encodings" -> `req_type`)
// with two more codes for the completer side, so all 8 TLP types the repo
// specifies (README "At a glance": "TLP types specified | 8") fit in 3 bits.
`define TLP_MEMRD32 3'b000
`define TLP_MEMRD64 3'b001
`define TLP_MEMWR32 3'b010
`define TLP_MEMWR64 3'b011
`define TLP_CFGRD0  3'b100
`define TLP_CFGWR0  3'b101
`define TLP_CPL     3'b110
`define TLP_CPLD    3'b111
