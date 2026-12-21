-module(driver_script_ffi).
-export([respond/3, watch/0, read_copy/1, watch_write/0, mark_last_row/1]).

%% Script the PostgreSQL peer of one authenticated client. Read through
%% Sync, regardless of TCP segmentation. SQL may include sensitive data,
%% so on a failed expectation report the phase and tags only.
-define(WAIT, 2000).

respond(_Client, _Listen, []) -> ok;
respond(Client, Listen, [{check_single, Expected, Reply} | Rest]) ->
    maybe
        {ok, Expected} ?= gen_tcp:recv(Client, byte_size(Expected), ?WAIT),
        ok ?= expect_quiet(Client),
        finish_response(Reply, Client, Listen, Rest)
    else
        {error, Reason} -> {error, Reason};
        _ -> {error, unexpected_simple_copy}
    end;
respond(Client, Listen, [Step | Rest]) ->
    maybe
        {ok, Frames} ?= receive_batch(Client, []),
        {ok, Bytes} ?= exchange(Step, Frames, Client, Listen),
        finish_response(Bytes, Client, Listen, Rest)
    else
        {error, Reason} ->
            gen_tcp:close(Client),
            {error, Reason}
    end.

finish_response(close, Client, _Listen, []) ->
    gen_tcp:close(Client);
finish_response(Bytes, Client, Listen, Rest) ->
    maybe
        ok ?= gen_tcp:send(Client, Bytes),
        respond(Client, Listen, Rest)
    end.

receive_batch(Client, Frames) ->
    maybe
        {ok, <<Tag, Size:32>>} ?= gen_tcp:recv(Client, 5, ?WAIT),
        {ok, Payload} ?= read_payload(Client, Size),
        continue_batch(Tag, Client, [{Tag, Payload} | Frames])
    end.

read_payload(_Client, 4) -> {ok, <<>>};
read_payload(Client, Size) when Size > 4, Size =< 16777216 ->
    gen_tcp:recv(Client, Size - 4, ?WAIT);
read_payload(_Client, _Size) -> {error, invalid_length}.

continue_batch(Tag, _Client, Frames) when Tag =:= $S; Tag =:= $Q ->
    {ok, lists:reverse(Frames)};
continue_batch(_Tag, Client, Frames) ->
    receive_batch(Client, Frames).

watch() -> {self(), make_ref()}.

read_copy({_Owner, Reference}) ->
    receive
        {Reference, Bytes} -> {ok, Bytes}
    after ?WAIT -> {error, <<"No COPY response">>}
    end.

exchange({split_prepare, First, Reply}, [{$P,_},{$D,_},{$S,_}], Client, _Listen) ->
    maybe
        ok ?= gen_tcp:send(Client, First),
        ok ?= expect_quiet(Client),
        {ok, Reply}
    end;
exchange({quiet_copy, Reply}, _Frames, Client, _Listen) ->
    maybe
        ok ?= expect_quiet(Client),
        {ok, Reply}
    end;
exchange({copy_cancel, Before, After},
         [{$P, _}, {$B, _}, {$E, _}, {$S, _}], Client, Listen) ->
    maybe
        ok ?= gen_tcp:send(Client, Before),
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        Result = wait_for_cancel(Socket, Client),
        gen_tcp:close(Socket),
        ok ?= Result,
        %% A late start is separated from the cancel connection close.
        %% The client may only send CopyFail after CopyInResponse.
        ok ?= before_late_start(Before, Client),
        {ok, After}
    end;
exchange({reject_write, Caller, Ready, Error},
         [{$P, _}, {$B, _}, {$E, _}, {$S, _}], Client, _Listen) ->
    maybe
        ok ?= gen_tcp:send(Client, Ready),
        {ok, <<$d, Size:32>>} ?= gen_tcp:recv(Client, 5, ?WAIT),
        {ok, <<_:65536/binary>>} ?= read_payload(Client, Size),
        ok ?= interrupt_write(Caller, Client, Error),
        ok ?= expect_quiet(Client),
        {ok, <<$Z, 5:32, $I>>}
    else
        {error, Reason} -> {error, Reason};
        _ -> {error, expected_data}
    end;
exchange({export, {Owner, Ref}, Reply},
         [{$P, <<0, Query/binary>>}, {$B, _}, {$E, _}, {$S, _}], _Client, _Listen) ->
    [Sql, _Types] = binary:split(Query, <<0>>),
    Owner ! {Ref, Sql},
    {ok, Reply};
exchange({import, Watch, Ready, Reply},
         [{$P, _}, {$B, _}, {$E, _}, {$S, _}], Client, _Listen) ->
    maybe
        ok ?= gen_tcp:send(Client, Ready),
        {ok, Chunks} ?= receive_batch(Client, []),
        finish_copy(Watch, lists:reverse(Chunks), Reply)
    end;
exchange(Step, Frames, _Client, Listen) ->
    answer(Step, Frames, Listen).

before_late_start(<<"1", 4:32, "2", 4:32>>, Client) ->
    expect_quiet(Client);
before_late_start(_Before, _Client) -> ok.

%% Only the test's row callback can mark the last row. Do not rely
%% on the peer seeing the first frame after the last write was queued.
watch_write() -> {self(), atomics:new(1, [])}.

mark_last_row({Caller, Flag}) when Caller =:= self() ->
    atomics:put(Flag, 1, 1),
    nil.

interrupt_write({Caller, Flag}, Client, Error) ->
    Deadline = erlang:monotonic_time(millisecond) + ?WAIT,
    maybe
        ok ?= await_write(Caller, Flag, Deadline),
        reject_pending(Caller, Client, Error)
    end.

await_write(Caller, Flag, Deadline) ->
    case {atomics:get(Flag, 1), process_info(Caller, status),
          erlang:monotonic_time(millisecond) < Deadline} of
        {1, {status, waiting}, _} -> ok;
        {_, _, false} -> {error, last_write_timeout};
        _ ->
            timer:sleep(1),
            await_write(Caller, Flag, Deadline)
    end.

%% Pause only the application caller while draining its last write.
reject_pending(Caller, Client, Error) ->
    true = erlang:suspend_process(Caller),
    try
        maybe
            ok ?= gen_tcp:send(Client, Error),
            {ok, Frames} ?= receive_batch(Client, []),
            check_interrupted_data(Frames, 121)
        end
    after
        erlang:resume_process(Caller)
    end.

check_interrupted_data([{$d, <<1:16, 0:32, 65535:16>>}, {$S, <<>>}], 0) -> ok;
check_interrupted_data([{$d, <<_:65536/binary>>} | Frames], Left) when Left > 0 ->
    check_interrupted_data(Frames, Left - 1);
check_interrupted_data([{$S, <<>>}], _) -> {error, missing_trailer};
check_interrupted_data(Rest, Left) ->
    {error, {expected_trailer_and_sync, Left, [Tag || {Tag,_} <- Rest]}}.

%% Reject a CopyFail that would race a cancellation on its own socket.
wait_for_cancel(Socket, Client) ->
    maybe
        ok ?= receive_cancel(Socket),
        ok ?= expect_quiet(Client)
    end.

expect_quiet(Client) ->
    case gen_tcp:recv(Client, 1, 40) of
        {error, timeout} -> ok;
        {error, Reason} -> {error, Reason};
        {ok, _Byte} -> {error, premature_copy_data}
    end.

finish_copy({Owner, Ref}, [{$S, <<>>}, {$c, <<>>} | Chunks], Reply) ->
    Owner ! {Ref, iolist_to_binary([Data || {$d, Data} <- lists:reverse(Chunks)])},
    {ok, Reply};
finish_copy(_Watch, _Frames, _Reply) -> {error, incomplete_copy}.

answer({check_frames, Expected, Reply}, Frames, _Listen) ->
    Bytes = << <<Tag, (byte_size(Payload) + 4):32, Payload/binary>>
               || {Tag, Payload} <- Frames >>,
    case Bytes of
        Expected -> {ok, Reply};
        _ -> {error, wrong_frontend_bytes}
    end;
answer({describe_bytes, Sql, Reply}, [{$P, Parse}, {$D, _}, {$S, _}], _Listen) ->
    case binary:split(Parse, <<0>>, [global]) of
        [_Name, Sql, <<>>, <<>>, <<>>] -> {ok, Reply};
        _ -> {error, wrong_sql_bytes}
    end;
answer({copy_reply, Reply}, [{$P, _}, {$B, _}, {$E, _}, {$S, _}], _Listen) ->
    {ok, Reply};
answer({close_prepare, Named}, [{$P, Parse}, {$D, Describe}, {$S, <<>>}], _Listen) ->
    [Name, _] = binary:split(Parse, <<0>>),
    case {Name =/= <<>>, Describe} of
        {Named, <<$S, Name:(byte_size(Name))/binary, 0>>} -> {ok, close};
        _ -> {error, unexpected_statement_name}
    end;
answer(close_portal, [{$P, _}, {$B, _}, {$D, _}, {$E, _}, {$S, _}], _Listen) ->
    {ok, close};
answer({check_health, Reply}, [{$Q, <<"SELECT 1", 0>>}], _Listen) ->
    {ok, Reply};
answer(close_health, [{$Q, <<"SELECT 1", 0>>}], _Listen) ->
    {ok, close};
answer({simple, Reply}, [{$Q, _}], _Listen) -> {ok, Reply};
answer({closing, Reply}, [{$C, _} | _], _Listen) -> {ok, Reply};
answer({portal, Reply}, [{$P, _}, {$B, _}, {$D, _}, {$E, _}, {$S, _}], _Listen) ->
    {ok, Reply};
answer({prepare, Reply}, [{$C, _} | Frames], Listen) ->
    maybe
        {ok, Answer} ?= answer({prepare, Reply}, Frames, Listen),
        {ok, <<"3", 4:32, Answer/binary>>}
    end;
answer({prepare, Reply}, [{$P, _}, {$D, _}, {$S, _}], _Listen) ->
    {ok, Reply};
answer({execute, Reply}, [{$B, _}, {$E, _}, {$S, _}], _Listen) ->
    {ok, Reply};
answer({bind, Expected, Reply}, [{$B, Payload}, {$E, _}, {$S, _}], _Listen) ->
    [_Portal, Statement] = binary:split(Payload, <<0>>),
    [_Name, Values] = binary:split(Statement, <<0>>),
    check_bind(Expected, Values, Reply);
answer({cancel_key, Key, Reply}, [{$Q, _}], Listen) ->
    maybe
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        Size = 8 + byte_size(Key),
        Packet = <<Size:32, 80877102:32, Key/binary>>,
        Received = gen_tcp:recv(Socket, Size, ?WAIT),
        gen_tcp:close(Socket),
        {ok, Packet} ?= Received,
        {ok, Reply}
    else
        _ -> {error, wrong_cancel_key}
    end;
answer({cancel, Tag, Reply}, [{Tag, _} | _], Listen) ->
    maybe
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        Result = receive_cancel(Socket),
        gen_tcp:close(Socket),
        ok ?= Result,
        {ok, Reply}
    end;
answer(Step, Frames, _Listen) ->
    {error, {unexpected_frames, element(1, Step), [Tag || {Tag, _} <- Frames]}}.

check_bind(Bytes, Bytes, Reply) -> {ok, Reply};
check_bind(_Expected, _Actual, _Reply) -> {error, incorrect_bind}.

receive_cancel(Socket) ->
    case gen_tcp:recv(Socket, 8, ?WAIT) of
        {ok, <<Size:32, 80877102:32>>} when Size >= 16, Size =< 268 ->
            receive_key(gen_tcp:recv(Socket, Size - 8, ?WAIT));
        _ -> {error, invalid_cancel}
    end.

receive_key({ok, _Key}) -> ok;
receive_key({error, Reason}) -> {error, Reason}.
