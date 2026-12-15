-module(dream_postgres_test_ffi).
-export([monotonic_milliseconds/0]).

monotonic_milliseconds() -> erlang:monotonic_time(millisecond).
