-- The databases of the encoding tests, on each driver server. The image
-- runs this file once, when it makes the database dream_test.
--
-- dream_sql_ascii stores bytes as they are and converts nothing, so a
-- notice there can hold bytes that are not UTF-8 even for a UTF-8 client.
-- dream_euc_jp stores Japanese text in EUC_JP, so a connection that reads
-- the server's own encoding gets bytes that are not UTF-8.
CREATE DATABASE dream_sql_ascii
  ENCODING 'SQL_ASCII' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;
CREATE DATABASE dream_euc_jp
  ENCODING 'EUC_JP' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;
