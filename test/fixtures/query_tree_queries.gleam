//// The queries of the `server_text` tests, as the bytes of each database's
//// own encoding. PostgreSQL 16 to 19 cut the query tree of each "cut"
//// query inside a character: the line of the column names passes 78
//// bytes there.
////
//// In EUC_JP, 日 is C6 FC, 本 is CB DC and 語 is B8 EC.

/// Five columns named 日本語0 to 日本語4, in UTF-8. The tree is cut after
/// the bytes E6 9C of 本 in 日本語3.
pub const utf8_cut_query = <<
  "SELECT * FROM (SELECT 0 AS \"日本語0\", 1 AS \"日本語1\", ":utf8,
  "2 AS \"日本語2\", 3 AS \"日本語3\", 4 AS \"日本語4\") AS t":utf8,
>>

/// The bytes where the tree of `utf8_cut_query` is cut: 日, the first two
/// bytes of 本, and the line break.
pub const utf8_cut = <<0xE6, 0x97, 0xA5, 0xE6, 0x9C, "\n":utf8>>

/// Six columns named x日本語0 to x日本語5, in EUC_JP. The tree is cut after
/// the byte C6 of 日 in x日本語5.
pub const euc_jp_cut_query = <<
  "SELECT * FROM (SELECT 0 AS \"x":utf8, 0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC,
  "0\", 1 AS \"x":utf8, 0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC, "1\", 2 AS \"x":utf8,
  0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC, "2\", 3 AS \"x":utf8, 0xC6, 0xFC, 0xCB,
  0xDC, 0xB8, 0xEC, "3\", 4 AS \"x":utf8, 0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC,
  "4\", 5 AS \"x":utf8, 0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC, "5\") AS t":utf8,
>>

/// The bytes where the tree of `euc_jp_cut_query` is cut: x, the first
/// byte of 日, and the line break.
pub const euc_jp_cut = <<"x":utf8, 0xC6, "\n":utf8>>

/// One column named 日本語, in EUC_JP.
pub const euc_jp_column_query = <<
  "SELECT 1 AS \"":utf8, 0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC, "\"":utf8,
>>

/// The name 日本語 in EUC_JP.
pub const euc_jp_name = <<0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC>>
