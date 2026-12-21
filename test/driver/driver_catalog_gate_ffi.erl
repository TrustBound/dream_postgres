-module(driver_catalog_gate_ffi).
-export([start/2, stop/1, hold/1, wait/1, release/1, loads/1, disconnect/1]).
-export([init/4, accept/4, session/3, relay/2]).

%% Forward local, plain PostgreSQL sessions. Only a Parse of one of the
%% two catalog statements can enter the gate. No timing assumptions or
%% shared database locks are needed to force one load to finish last.
-define(WAIT, 5000).

start(Port, MissingDescription) ->
    Ref = make_ref(),
    Gate = spawn(?MODULE, init, [self(), Ref, Port, MissingDescription]),
    receive
        {Ref, {ok, Local}} -> {ok, {Local, Gate}};
        {Ref, error} -> {error, <<"Cannot start the catalog gate">>}
    after ?WAIT -> {error, <<"No listener for the catalog gate">>}
    end.

stop(Gate) ->
    Monitor = monitor(process, Gate),
    exit(Gate, shutdown),
    receive {'DOWN', Monitor, process, Gate, _} -> nil end.

hold(Gate) -> call(Gate, hold).
release(Gate) -> call(Gate, release).
disconnect(Gate) -> call(Gate, disconnect).
loads(Gate) -> call(Gate, loads).

wait(Gate) ->
    receive {Gate, blocked} -> {ok, nil}
    after ?WAIT -> {error, <<"The catalog statement never reached the gate">>}
    end.

call(Gate, Request) ->
    Ref = make_ref(),
    Gate ! {self(), Ref, Request},
    receive {Ref, Result} -> Result
    after ?WAIT -> {error, <<"The catalog gate did not respond">>}
    end.

init(Owner, Ref, Port, Missing) ->
    monitor(process, Owner),
    Options = [binary, {ip, {127,0,0,1}}, {active, false}, {reuseaddr, true}],
    maybe
        {ok, Listen} ?= gen_tcp:listen(0, Options),
        {ok, Local} ?= inet:port(Listen),
        spawn_link(?MODULE, accept, [Listen, self(), Port, Missing]),
        Owner ! {Ref, {ok, Local}},
        loop(idle, [], none)
    else
        _ -> Owner ! {Ref, error}
    end.

loop(State, Loads, Previous) ->
    receive
        {'DOWN', _, process, _, _} -> exit(shutdown);
        {From, Ref, hold} when State =:= idle ->
            From ! {Ref, {ok, nil}},
            loop({armed, From}, Loads, Previous);
        {From, Ref, release} ->
            resume(State),
            From ! {Ref, {ok, nil}},
            loop(idle, Loads, Previous);
        {From, Ref, loads} ->
            From ! {Ref, {ok, lists:reverse(Loads)}},
            loop(State, Loads, Previous);
        {From, Ref, disconnect} when Previous =/= none ->
            gen_tcp:close(Previous),
            From ! {Ref, {ok, nil}},
            loop(State, Loads, none);
        {From, Ref, {load, Kind, Client}} ->
            Next = arrive(State, From, Ref),
            loop(Next, [Kind | Loads], Client);
        {From, Ref, _} ->
            From ! {Ref, {error, <<"Invalid gate transition">>}},
            loop(State, Loads, Previous)
    end.

arrive({armed, Owner}, From, Ref) ->
    Owner ! {self(), blocked},
    {held, From, Ref};
arrive(State, From, Ref) ->
    From ! {Ref, {ok, nil}},
    State.

resume({held, Client, Ref}) -> Client ! {Ref, {ok, nil}};
resume(_) -> ok.

accept(Listen, Gate, Port, Missing) ->
    maybe
        {ok, Client} ?= gen_tcp:accept(Listen),
        Worker = spawn_link(?MODULE, session, [Gate, Port, Missing]),
        ok ?= gen_tcp:controlling_process(Client, Worker),
        Worker ! {Gate, Client},
        accept(Listen, Gate, Port, Missing)
    end.

session(Gate, Port, Missing) ->
    receive
        {Gate, Client} ->
            maybe
                {ok, Server} ?= gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}], ?WAIT),
                {ok, <<Size:32, 3:16, 0:16>> = Header} ?= gen_tcp:recv(Client, 8, ?WAIT),
                true ?= Size > 8 andalso Size < 65536,
                {ok, Options} ?= gen_tcp:recv(Client, Size - 8, ?WAIT),
                ok ?= gen_tcp:send(Server, [Header, Options]),
                spawn_link(?MODULE, relay, [Server, Client]),
                forward(Client, Server, Gate, Missing)
            end
    after ?WAIT -> ok
    end.

relay(Server, Client) ->
    case gen_tcp:recv(Server, 0) of
        {ok, Data} ->
            maybe
                ok ?= gen_tcp:send(Client, Data),
                relay(Server, Client)
            end;
        {error, _Reason} -> gen_tcp:close(Client)
    end.

forward(Client, Server, Gate, Missing) ->
    maybe
        {ok, <<Tag, Size:32>> = Header} ?= gen_tcp:recv(Client, 5),
        true ?= Size >= 4 andalso Size =< 16777216,
        {ok, Body} ?= payload(Client, Size),
        ok ?= route(statement(Tag, Body), Gate, Client, Server, [Header, Body], Missing),
        forward(Client, Server, Gate, Missing)
    end.

payload(_Client, 4) -> {ok, <<>>};
payload(Client, Size) -> gen_tcp:recv(Client, Size - 4, ?WAIT).

statement($P, Body) ->
    [_Name, Sql] = binary:split(Body, <<0>>),
    classify(Sql);
statement(_Tag, _Body) -> pass.

classify(<<"SELECT 'type', t.oid,", _/binary>>) -> built_ins;
classify(<<"WITH RECURSIVE parts(oid)", _/binary>>) -> user_type;
classify(<<"SELECT NULL AS dream_absent", 0, _/binary>>) -> absent;
classify(<<"SELECT NULL AS dream_failed", 0, _/binary>>) -> failed;
classify(_) -> pass.

route(pass, _Gate, _Client, Server, Frame, _Missing) ->
    gen_tcp:send(Server, Frame);
route(failed, Gate, Client, Server, Frame, Missing) ->
    %% Preserve ReadyForQuery's failed-transaction marker. PostgreSQL
    %% has already refused the division in the actual transaction.
    Size = byte_size(Missing) - 1,
    <<Prefix:Size/binary, $I>> = Missing,
    route(absent, Gate, Client, Server, Frame, <<Prefix/binary, $E>>);
route(absent, _Gate, Client, _Server, _Frame, Missing) ->
    %% Only this query is synthetic. The following OID lookup goes to the
    %% database, which must report an empty table for the nonexistent type.
    maybe
        {ok, <<$D, Size:32>>} ?= gen_tcp:recv(Client, 5, ?WAIT),
        true ?= Size > 4 andalso Size < 1024,
        {ok, <<$S, _/binary>>} ?= payload(Client, Size),
        {ok, <<$S, 4:32>>} ?= gen_tcp:recv(Client, 5, ?WAIT),
        gen_tcp:send(Client, Missing)
    end;
route(Kind, Gate, Client, Server, Frame, _Missing) ->
    maybe
        {ok, nil} ?= call(Gate, {load, Kind, Client}),
        gen_tcp:send(Server, Frame)
    end.
