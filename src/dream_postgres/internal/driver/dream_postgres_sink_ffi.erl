-module(dream_postgres_sink_ffi).
-export([new_drop_flag/0, deliver/4]).

%% The delivery of dream_postgres/internal/driver/sink: the one place where the
%% driver catches a crash.
%%
%% Each sink has one drop flag, an atomics array of one, which every copy
%% of the sink shares, in every process that holds one. A pool gives copies
%% of its sinks to each connection: the flag drops a crashed map for each
%% of them at once, and for each connection that starts later.

new_drop_flag() ->
    atomics:new(1, []).

%% A named subject can lose its registration between conversion and
%% send. Keep both operations inside the guard. No failed delivery may
%% take down a database session, its pool or other listeners.
%% The atoms are the constructors of the Gleam type Delivery.
deliver(Dropped, Map, Send, Event) ->
    case atomics:get(Dropped, 1) of
        1 -> delivery_failed;
        0 -> deliver_live(Dropped, Map, Send, Event)
    end.

deliver_live(Dropped, Map, Send, Event) ->
    try
        Send(Map(Event)),
        delivered
    catch
        _Class:_Reason ->
            atomics:put(Dropped, 1, 1),
            delivery_failed
    end.
