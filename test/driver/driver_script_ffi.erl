-module(driver_script_ffi).
-export([respond/3]).

%% Script the PostgreSQL peer of one authenticated client. Read through
%% Sync, regardless of TCP segmentation. SQL may include sensitive data,
%% so on a failed expectation report the phase and tags only.
-define(WAIT, 2000).

respond(_Client, _Listen, []) -> ok;
respond(Client, Listen, [Step | Rest]) ->
    maybe
        {ok, Frames} ?= receive_batch(Client, []),
        {ok, Bytes} ?= answer(Step, Frames, Listen),
        ok ?= gen_tcp:send(Client, Bytes),
        respond(Client, Listen, Rest)
    else
        {error, Reason} ->
            gen_tcp:close(Client),
            {error, Reason}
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
