-module(driver_connection_test_ffi).
-export([unique_lock_key/0]).

%% An advisory lock key that no other test of this run uses. The keys start
%% at 100000, far from the fixed keys that some tests use.
unique_lock_key() -> 100000 + erlang:unique_integer([positive]).
