-module(driver_proxy_ffi).
%% Process entry points for this test server.
-export([listen/3, replace_bind/2, watch_bind/1, read_bind/1, script/2, finish_script/1]).
-export([start/1, inject/2, close_client/1, reset_client/1, stop_reading/1,
         stop_listening/1, answer_next_request/2, freeze/1, next_kept/1,
         watch_client_end/1, client_end/1, stop/1]).

%% A TCP proxy between a connection process and a driver server, for the
%% connection tests: it passes every byte both ways, and on a command it
%% does what a broken network or server does.
%%
%% start(ServerPort) listens on a free port of localhost and gives
%% {ok, {Port, Proxy}}, or {error, Reason} as a text when it cannot
%% listen. The proxy accepts one client, connects to the server, and
%% passes bytes until a command:
%%
%% - inject(Proxy, Bytes): sends Bytes to the client, as if the server sent
%%   them;
%% - close_client(Proxy): closes the client's socket;
%% - reset_client(Proxy): resets the client's socket (linger 0);
%% - stop_reading(Proxy): reads nothing more from the client, so its sends
%%   fill the buffers and block;
%% - stop_listening(Proxy): closes the listening socket, so a new connect to
%%   the proxy is refused, and the session goes on;
%% - answer_next_request(Proxy, Bytes): the next bytes from the client do
%%   not reach the server; the proxy answers them with Bytes and then reads
%%   nothing more from the client.
%% - freeze(Proxy): the proxy keeps each byte that the client of now sends,
%%   and sends nothing of it to the server, as a network that drops the
%%   client's packets. It gives a reference for next_kept, which waits at
%%   most 5 seconds for the next bytes that the proxy kept, and gives
%%   {ok, Bytes} or {error, Text}. A new client is never frozen.
%%
%% Each command waits until the proxy did it.
%%
%% stop(Proxy) ends the proxy at once. Its sockets close with it, so the
%% server ends the session even when the proxy stopped reading, and saw
%% no close of the client.
%%
%% watch_client_end(Proxy) asks for the last bytes that the client sends
%% before it closes its socket; client_end(Watch) waits for them, so a test
%% can see whether a client ended with a Terminate.

start(ServerPort) ->
    Caller = self(),
    Ready = make_ref(),
    Proxy = spawn(?MODULE, listen, [Caller, Ready, ServerPort]),
    receive
        {Ready, {ok, Port}} -> {ok, {Port, Proxy}};
        {Ready, {error, Reason}} -> {error, describe(Reason)}
    end.

inject(Proxy, Bytes) -> command(Proxy, {inject, Bytes}).
close_client(Proxy) -> command(Proxy, close_client).
reset_client(Proxy) -> command(Proxy, reset_client).
stop_reading(Proxy) -> command(Proxy, stop_reading).
stop_listening(Proxy) -> command(Proxy, stop_listening).
answer_next_request(Proxy, Bytes) -> command(Proxy, {answer_next_request, Bytes}).

freeze(Proxy) ->
    Reference = make_ref(),
    command(Proxy, {freeze, self(), Reference}),
    Reference.

next_kept(Reference) ->
    receive
        {Reference, Bytes} -> {ok, Bytes}
    after 5000 -> {error, <<"the proxy kept no bytes within 5 seconds">>}
    end.

watch_client_end(Proxy) ->
    Reference = make_ref(),
    Proxy ! {watch, self(), Reference},
    Reference.

client_end(Reference) ->
    receive
        {Reference, LastBytes} -> LastBytes
    end.

stop(Proxy) ->
    exit(Proxy, kill),
    nil.

command(Proxy, Command) ->
    Reference = make_ref(),
    Proxy ! {command, self(), Reference, Command},
    receive
        {Reference, done} -> nil
    end.

listen(Caller, Ready, ServerPort) ->
    Options = [binary, {ip, {127,0,0,1}}, {active, false}, {reuseaddr, true}],
    case gen_tcp:listen(0, Options) of
        {ok, Listen} ->
            listening(Caller, Ready, ServerPort, Listen, inet:port(Listen));
        {error, Reason} ->
            Caller ! {Ready, {error, Reason}}
    end.

listening(Caller, Ready, ServerPort, Listen, {ok, Port}) ->
    Caller ! {Ready, {ok, Port}},
    accept(Listen, ServerPort, none);
listening(Caller, Ready, _ServerPort, Listen, {error, Reason}) ->
    gen_tcp:close(Listen),
    Caller ! {Ready, {error, Reason}}.

%% One client after the other: a client that connects again after a loss
%% gets a new session with the server. A failed accept ends the proxy
%% (also after stop_listening). A client whose server connection fails is
%% closed, so it sees a lost connection.
accept(Listen, ServerPort, Watch) ->
    case gen_tcp:accept(Listen) of
        {ok, Client} -> connect_server(Listen, ServerPort, Watch, Client);
        {error, _Reason} -> gen_tcp:close(Listen)
    end.

%% stop_listening closes the listening socket by its name in the process
%% dictionary; the next accept then fails, and the proxy ends. A new
%% client is never frozen.
connect_server(Listen, ServerPort, Watch, Client) ->
    case gen_tcp:connect("localhost", ServerPort, [binary, {active, once}]) of
        {ok, Server} ->
            put(listen_socket, Listen),
            erase(frozen),
            erase(replace_bind),
            NextWatch = read_client(Client, Server, <<>>, Watch),
            accept(Listen, ServerPort, NextWatch);
        {error, _Reason} ->
            gen_tcp:close(Client),
            accept(Listen, ServerPort, Watch)
    end.

loop(Client, Server, Last, Watch) ->
    receive
        {tcp, Client, Bytes} ->
            record_bind(get(bind_watch), Bytes),
            client_bytes(get(answer_next_request), Client, Server, Bytes, Watch);
        {tcp, Server, Bytes} ->
            gen_tcp:send(Client, Bytes),
            case inet:setopts(Server, [{active, once}]) of
                ok -> loop(Client, Server, Last, Watch);
                {error, _Reason} -> server_closed(Client, Watch)
            end;
        {command, From, Reference, Command} ->
            Next = run(Command, Client),
            From ! {Reference, done},
            after_command(Next, Client, Server, Last, Watch);
        {watch, From, Reference} ->
            loop(Client, Server, Last, {From, Reference});
        {tcp_closed, Client} ->
            client_closed(Server, Last, Watch);
        {tcp_closed, Server} ->
            server_closed(Client, Watch)
    end.

%% Passes the client's bytes to the server, or keeps them after freeze,
%% or, after answer_next_request, answers them and reads nothing more
%% from the client. A failed send ends the session as a close of the
%% other side does.
client_bytes(undefined, Client, Server, Bytes, Watch) ->
    case pass_or_keep(get(frozen), Server, transform(get(replace_bind), Bytes)) of
        ok -> read_client(Client, Server, Bytes, Watch);
        {error, _Reason} -> server_closed(Client, Watch)
    end;
client_bytes(Answer, Client, Server, Bytes, Watch) ->
    erase(answer_next_request),
    case gen_tcp:send(Client, Answer) of
        ok ->
            inet:setopts(Client, [{recbuf, 1024}]),
            loop(Client, Server, Bytes, Watch);
        {error, _Reason} ->
            client_closed(Server, Bytes, Watch)
    end.

%% Asks for the next bytes of the client. A client socket that is closed
%% already ends the session as a close of the client does.
read_client(Client, Server, Last, Watch) ->
    case inet:setopts(Client, [{active, once}]) of
        ok -> loop(Client, Server, Last, Watch);
        {error, _Reason} -> client_closed(Server, Last, Watch)
    end.

client_closed(Server, Last, Watch) ->
    report_end(Watch, Last),
    gen_tcp:close(Server),
    none.

server_closed(Client, Watch) ->
    gen_tcp:close(Client),
    Watch.

describe(Reason) ->
    unicode:characters_to_binary(io_lib:format("~p", [Reason])).

%% After a close or a reset the session is over, and the proxy waits for
%% the next client.
after_command({script, Owner, Reference, Exchanges}, Client, Server, Last, Watch) ->
    Result = driver_script_ffi:respond(Client, get(listen_socket), Exchanges),
    Owner ! {Reference, Result},
    read_client(Client, Server, Last, Watch);
after_command(continue, Client, Server, Last, Watch) ->
    loop(Client, Server, Last, Watch);
after_command(ended, _Client, Server, _Last, Watch) ->
    gen_tcp:close(Server),
    Watch.

pass_or_keep(undefined, Server, Bytes) ->
    gen_tcp:send(Server, Bytes);
pass_or_keep({Keeper, Reference}, _Server, Bytes) ->
    Keeper ! {Reference, Bytes},
    ok.

report_end({From, Reference}, Last) -> From ! {Reference, Last};
report_end(none, _Last) -> ok.

run({script, _, _, _} = Script, Client) ->
    inet:setopts(Client, [{active, false}]),
    Script;
run({replace_bind, Fields}, _Client) ->
    put(replace_bind, {Fields, <<>>}),
    continue;
run({bind_watch, Observer, Reference}, _Client) ->
    put(bind_watch, {Observer, Reference, <<>>}),
    continue;
run({inject, Bytes}, Client) ->
    gen_tcp:send(Client, Bytes),
    continue;
run(close_client, Client) ->
    gen_tcp:close(Client),
    ended;
run(reset_client, Client) ->
    inet:setopts(Client, [{linger, {true, 0}}]),
    gen_tcp:close(Client),
    ended;
run({freeze, Keeper, Reference}, _Client) ->
    put(frozen, {Keeper, Reference}),
    continue;
run({answer_next_request, Bytes}, _Client) ->
    put(answer_next_request, Bytes),
    continue;
run(stop_listening, _Client) ->
    gen_tcp:close(get(listen_socket)),
    continue;
run(stop_reading, Client) ->
    inet:setopts(Client, [{active, false}, {recbuf, 1024}]),
    continue.

%% Begin between queries on an established plain connection. Accumulate
%% complete frames across TCP reads. Ignore statement and portal names.
%% Arm between runs of the same prepared statement. Preserve its name
%% and any following messages even across fragmented TCP packets.
replace_bind(Proxy, Fields) ->
    command(Proxy, {replace_bind, Fields}).

transform(undefined, Bytes) -> Bytes;
transform({Fields, Prefix}, Bytes) ->
    next_frame(Fields, <<Prefix/binary, Bytes/binary>>).

next_frame(Fields, <<Tag, Size:32, Payload:(Size - 4)/binary, More/binary>>) ->
    replace_fields(Tag, Size, Fields, Payload, More);
next_frame(Fields, Partial) ->
    put(replace_bind, {Fields, Partial}),
    <<>>.

replace_fields($B, _Size, Fields, Payload, More) ->
    erase(replace_bind),
    [Portal, Statement] = binary:split(Payload, <<0>>),
    [Name, _Values] = binary:split(Statement, <<0>>),
    Body = <<Portal/binary, 0, Name/binary, 0, Fields/binary>>,
    <<$B, (byte_size(Body) + 4):32, Body/binary, More/binary>>;
replace_fields(Tag, Size, Fields, Payload, More) ->
    Rest = next_frame(Fields, More),
    <<Tag, Size:32, Payload/binary, Rest/binary>>.

watch_bind(Proxy) ->
    Reference = make_ref(),
    command(Proxy, {bind_watch, self(), Reference}),
    Reference.

read_bind(Reference) ->
    receive
        {Reference, Payload} -> {ok, Payload}
    after 2000 -> {error, <<"No Bind arrived from the client">>}
    end.

record_bind(undefined, _Bytes) -> ok;
record_bind({Observer, Reference, Prefix}, Bytes) ->
    read_frame(Observer, Reference, <<Prefix/binary, Bytes/binary>>).

read_frame(Observer, Reference, <<Tag, Size:32, Payload:(Size - 4)/binary, More/binary>>) ->
    check_frame(Tag, Observer, Reference, Payload, More);
read_frame(Observer, Reference, Partial) ->
    put(bind_watch, {Observer, Reference, Partial}).

check_frame($B, Observer, Reference, Payload, _More) ->
    erase(bind_watch),
    [_Portal, Statement] = binary:split(Payload, <<0>>),
    [_Name, Parameters] = binary:split(Statement, <<0>>),
    Observer ! {Reference, Parameters};
check_frame(_Tag, Observer, Reference, _Payload, More) ->
    read_frame(Observer, Reference, More).

%% Arm only between queries. The proxy owns the client socket throughout.
script(Proxy, Exchanges) ->
    Reference = make_ref(),
    command(Proxy, {script, self(), Reference, Exchanges}),
    Reference.

finish_script(Reference) ->
    receive
        {Reference, ok} -> {ok, nil};
        {Reference, {error, Reason}} -> {error, describe(Reason)}
    after 3000 -> {error, <<"No script completion">>}
    end.
