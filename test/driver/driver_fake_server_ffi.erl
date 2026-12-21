-module(driver_fake_server_ffi).
%% Process entry points for this test server.
-export([listen/3]).
-export([start/1, client_closed/1, start_silent/0, start_deaf/1,
         start_deaf_then_reset/1, next_socket_message/0,
         start_tls_then_bad_record/2, send_bad_record/1]).

%% A fake PostgreSQL server for the transport tests: it does one thing a
%% real server never does, then reports whether the client closed its end.
%%
%% start(Behavior) listens on a free port of localhost and gives
%% {Port, Reference}. The server accepts one connection, reads the
%% 8-byte SSLRequest, and then:
%%
%% - {answer, Bytes}: sends Bytes;
%% - reset: closes the socket with linger 0, so the client gets a reset;
%% - {tls, CertificateFile, KeyFile}: sends S and starts TLS with that
%%   certificate;
%% - not_tls: sends S, reads the client's TLS hello, and answers with bytes
%%   that are not TLS.
%%
%% It then waits for the client to close, and sends {Reference, closed}, or
%% {Reference, open} when 5 seconds pass first. After that it accepts one
%% more connection and keeps it open until the client closes it, for the
%% tests where the client connects again.
%%
%% start gives {ok, {Port, Reference}}, or {error, Reason} when the server
%% cannot listen. client_closed gives {ok, true} or {ok, false}, or
%% {error, Reason} when a step of the server failed. Reason is a text.
%%
%% start_silent() gives {ok, Port} of a server that accepts one connection
%% and never sends a byte, until the client closes, or {error, Reason}.

%% start_tls_then_bad_record(CertificateFile, KeyFile) gives
%% {ok, {Port, Server}} of a server that answers S, does the TLS handshake,
%% and waits. send_bad_record(Server) makes it send a record that no key of
%% the session protects, so the client's TLS layer raises an alert, and
%% gives {ok, nil} once it is sent. The test arms its read first, so the
%% alert reaches it in a fixed order.

-define(WAIT, 5000).

%% next_socket_message() gives the next message of a TCP or TLS socket of
%% the calling process, and leaves the other messages, for example the
%% fake server's own report, or {error, Text} after 5 seconds.

start(Behavior) ->
    open(self(), make_ref(), {report, Behavior}).

start_silent() ->
    open_port_only(silent).

open_port_only(Behavior) ->
    case open(self(), make_ref(), Behavior) of
        {ok, {Port, _Reference}} -> {ok, Port};
        {error, Reason} -> {error, Reason}
    end.


%% start_deaf(Bytes) gives {ok, Port} of a server that accepts one
%% connection, sends Bytes at once, and never reads a byte, so the
%% client's sends fill the buffers and block. It closes the connection
%% after ten seconds.
start_deaf(Bytes) ->
    open_port_only({deaf, Bytes}).


%% start_deaf_then_reset(Bytes) gives {ok, Port} of a server that
%% accepts one connection, sends Bytes, and reads nothing, as start_deaf
%% does. It watches the commands that the client's socket gets (a trace of
%% the port, which is in this VM), and resets the connection (linger 0)
%% once a command starts with p, the type byte of a PasswordMessage. The
%% client's queue is full and the server reads nothing, so that send is
%% still waiting when the reset comes. The trace starts before Bytes go
%% out, so no p can come before it.
start_deaf_then_reset(Bytes) ->
    open_port_only({deaf_reset, Bytes}).

run_server(Listen, Caller, Reference, {report, Behavior}) ->
    Caller ! {Reference, serve(Listen, Behavior)},
    second_connection(Listen);
run_server(Listen, Caller, Reference, {bad_record, Options}) ->
    Caller ! {Reference, {server, self()}},
    serve(Listen, {bad_record, Options}),
    gen_tcp:close(Listen);
run_server(Listen, _Caller, _Reference, Behavior) ->
    serve(Listen, Behavior),
    gen_tcp:close(Listen).


%% The client's socket: the port of this VM whose own address is the
%% server's peer.
client_port(Peer) ->
    Ports = [Port || Port <- erlang:ports(),
                     erlang:port_info(Port, name) =:= {name, "tcp_inet"},
                     inet:sockname(Port) =:= {ok, Peer}],
    one_port(Ports).

one_port([Port]) -> {ok, Port};
one_port(_Ports) -> {error, no_single_client_port}.

%% With no PasswordMessage within 5 seconds the server closes without a
%% reset, so the test fails with another error.
reset_after(ok, Socket) ->
    inet:setopts(Socket, [{linger, {true, 0}}]),
    gen_tcp:close(Socket);
reset_after(timeout, Socket) ->
    gen_tcp:close(Socket).

%% prim_inet:send gives the port a header with the reference of the
%% reply, then the bytes (prim_inet.erl, send/3).
wait_for_password_send() ->
    receive
        {trace, _Port, 'receive', {_Owner, {command, [_Header, Data]}}} ->
            password_send(first_byte(Data));
        {trace, _Port, 'receive', _Other} ->
            wait_for_password_send()
    after ?WAIT -> timeout
    end.

password_send($p) -> ok;
password_send(_Byte) -> wait_for_password_send().

first_byte(<<Byte, _/binary>>) -> Byte;
first_byte([First | Rest]) -> first_byte_of_list(first_byte(First), Rest);
first_byte(_Empty) -> none.

first_byte_of_list(none, Rest) -> first_byte(Rest);
first_byte_of_list(Byte, _Rest) -> Byte.

next_socket_message() ->
    receive
        {Tag, _Socket, _Value} = Message
          when Tag =:= tcp; Tag =:= tcp_error; Tag =:= ssl; Tag =:= ssl_error ->
            {ok, Message};
        {Tag, _Socket} = Message when Tag =:= tcp_closed; Tag =:= ssl_closed ->
            {ok, Message}
    after ?WAIT -> {error, <<"no socket message within 5 seconds">>}
    end.

start_tls_then_bad_record(CertificateFile, KeyFile) ->
    Caller = self(),
    Reference = make_ref(),
    Options = [{certfile, binary_to_list(CertificateFile)},
               {keyfile, binary_to_list(KeyFile)},
               {log_level, none}],
    Serve = {bad_record, Options},

    case open(Caller, Reference, Serve) of
        {ok, {Port, Reference}} -> server_of(Port, Reference);
        {error, Reason} -> {error, Reason}
    end.

server_of(Port, Reference) ->
    receive
        {Reference, {server, Server}} -> {ok, {Port, Server}}
    after ?WAIT -> {error, <<"the server gave no process within 5 seconds">>}
    end.

send_record_on_command(Socket, TlsSocket) ->
    receive
        {send_bad_record, From, Reference} ->
            %% A record header for application data, then 5 bytes that no
            %% key of the session protects.
            Sent = gen_tcp:send(Socket, <<23, 3, 3, 0, 5, "hello">>),
            From ! {Reference, Sent},
            wait_for_close(ssl, TlsSocket)
    after ?WAIT ->
        {error, <<"no command within 5 seconds">>}
    end.

send_bad_record(Server) ->
    Reference = make_ref(),
    Server ! {send_bad_record, self(), Reference},
    receive
        {Reference, ok} -> {ok, nil};
        {Reference, {error, Reason}} ->
            {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    after ?WAIT -> {error, <<"the server did not send the record within 5 seconds">>}
    end.

%% Starts a process that listens on a free port and then uses the selected behavior on
%% the listen socket. Gives {ok, {Port, Reference}} once it listens.
open(Caller, Reference, Serve) ->
    spawn(?MODULE, listen, [Caller, Reference, Serve]),
    receive
        {Reference, {ready, Port}} -> {ok, {Port, Reference}};
        {Reference, {failed, Reason}} -> {error, Reason}
    end.

client_closed(Reference) ->
    receive
        {Reference, closed} -> {ok, true};
        {Reference, open} -> {ok, false};
        {Reference, {failed, Reason}} -> {error, Reason}
    end.

listen(Caller, Reference, Serve) ->
    Options = [binary, {active, false}, {reuseaddr, true}],
    case gen_tcp:listen(0, Options) of
        {ok, Listen} ->
            listening(Caller, Reference, Serve, Listen, inet:port(Listen));
        {error, Reason} ->
            Caller ! {Reference, failed(Reason)}
    end.

listening(Caller, Reference, Serve, Listen, {ok, Port}) ->
    Caller ! {Reference, {ready, Port}},
    run_server(Listen, Caller, Reference, Serve);
listening(Caller, Reference, _Serve, Listen, {error, Reason}) ->
    gen_tcp:close(Listen),
    Caller ! {Reference, failed(Reason)}.

serve(Listen, Behavior) ->
    maybe
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        {ok, Outcome} ?= handle_socket(Socket, Behavior),
        Outcome
    else
        {error, Reason} -> failed(Reason)
    end.

handle_socket(Socket, silent) ->
    {ok, wait_for_close(gen_tcp, Socket)};
handle_socket(Socket, {deaf, Bytes}) ->
    gen_tcp:send(Socket, Bytes),
    receive after 10000 -> {ok, gen_tcp:close(Socket)} end;
handle_socket(Socket, {deaf_reset, Bytes}) ->
    maybe
        {ok, Peer} ?= inet:peername(Socket),
        {ok, ClientPort} ?= client_port(Peer),
        erlang:trace(ClientPort, true, ['receive']),
        gen_tcp:send(Socket, Bytes),
        {ok, reset_after(wait_for_password_send(), Socket)}
    end;
handle_socket(Socket, Behavior) ->
    maybe
        {ok, _Request} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        behave(Socket, Behavior)
    end.

behave(Socket, {answer, Bytes}) ->
    maybe
        ok ?= gen_tcp:send(Socket, Bytes),
        {ok, wait_for_close(gen_tcp, Socket)}
    end;
behave(Socket, reset) ->
    maybe
        ok ?= inet:setopts(Socket, [{linger, {true, 0}}]),
        gen_tcp:close(Socket),
        {ok, closed}
    end;
behave(Socket, not_tls) ->
    maybe
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, _Hello} ?= gen_tcp:recv(Socket, 0, ?WAIT),
        behave(Socket, {answer, <<"this is not TLS">>})
    end;
behave(Socket, {bad_record, Options}) ->
    maybe
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, TlsSocket} ?= ssl:handshake(Socket, Options, ?WAIT),
        {ok, send_record_on_command(Socket, TlsSocket)}
    end;
behave(Socket, {tls, CertificateFile, KeyFile}) ->
    Options = [{certfile, binary_to_list(CertificateFile)},
               {keyfile, binary_to_list(KeyFile)},
               {log_level, none}],
    maybe
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, tls_handshake(ssl:handshake(Socket, Options, ?WAIT), Socket)}
    end.

tls_handshake({ok, TlsSocket}, _Socket) -> wait_for_close(ssl, TlsSocket);
tls_handshake({error, _Reason}, Socket) -> wait_for_close(gen_tcp, Socket).


failed(Reason) ->
    {failed, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}.

wait_for_close(Module, Socket) ->
    case Module:recv(Socket, 0, ?WAIT) of
        {error, closed} -> closed;
        {error, timeout} -> open;
        {error, _Other} -> closed;
        {ok, _Bytes} -> wait_for_close(Module, Socket)
    end.

second_connection(Listen) ->
    case gen_tcp:accept(Listen, ?WAIT) of
        {ok, Socket} -> wait_for_close(gen_tcp, Socket);
        {error, _Reason} -> ok
    end,
    gen_tcp:close(Listen).
