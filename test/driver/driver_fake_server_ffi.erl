-module(driver_fake_server_ffi).
%% Process entry points for this test server.
-export([listen/3]).
-export([start_fixture/2, read_exchange/1, read_echo/1]).
-export([start_challenge/2, check_exchange/1, start_recording/2, start_default_recording/2, start_prefixes/1, read_prefix/1, start/1, client_closed/1, start_silent/0, start_deaf/1,
         start_deaf_then_reset/1, start_fault/1]).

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

-define(WAIT, 5000).

%% A public client starts a plain or TLS session. Wait for its first
%% request before breaking the socket to avoid a race with startup.
start_fault(Fault) -> open_port_only({fault, Fault}).

%% Observe the mechanism and compare two fresh client-first messages.
%% Close before asking for any proof. Never return authentication data.
start_fixture(Mode, Expected) ->
    open(self(), make_ref(), {fixture, Mode, Expected}).

read_exchange(Reference) ->
    receive
        {Reference, {ok, Size}} -> {ok, Size};
        {Reference, _} -> {error, <<"Expected a complete SCRAM login">>}
    after ?WAIT -> {error, <<"No authentication fixture result">>}
    end.

read_echo(Reference) ->
    receive
        {Reference, {echo, Nonce}} -> {ok, Nonce};
        {Reference, _} -> {error, <<"Expected the exact client nonce">>}
    after ?WAIT -> {error, <<"No nonce returned">>}
    end.

start_challenge(Tls, Methods) ->
    open(self(), make_ref(), {challenge, Tls, Methods}).

check_exchange(Ref) ->
    receive {Ref, Result} -> Result
    after ?WAIT -> {error, <<"No mechanism selected">>}
    end.

%% The default-port telemetry test must own the listener before the
%% client starts. Refuse to run if another server already owns the port.
start_default_recording(Bytes, Steps) ->
    open_port_only({default_recording, Bytes, Steps}).

start_recording(Bytes, Steps) -> open_port_only({recording, Bytes, Steps}).
start_prefixes(Bytes) -> open(self(), make_ref(), {prefixes, Bytes}).

read_prefix(Reference) ->
    receive
        {Reference, {prefix, Result}} -> Result
    after ?WAIT -> {error, <<"No prefix acknowledgement">>}
    end.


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

run_server(Listen, Caller, Reference, {fixture, Mode, Expected}) ->
    Result = driver_auth_peer_ffi:serve(Listen, Mode, Expected),
    gen_tcp:close(Listen),
    Caller ! {Reference, Result};
run_server(Listen, Caller, Reference, {challenge, Tls, Methods}) ->
    Result = check_exchanges(Listen, Tls, Methods),
    gen_tcp:close(Listen),
    Caller ! {Reference, Result};
run_server(Listen, Caller, Reference, {prefixes, Bytes}) ->
    serve_prefixes(Listen, Bytes, 0, Caller, Reference),
    gen_tcp:close(Listen);
run_server(Listen, _Caller, _Reference, {recording, Bytes, Steps}) ->
    maybe
        {ok, Socket} ?= receive_startup(Listen),
        ok ?= gen_tcp:send(Socket, Bytes),
        ok ?= driver_script_ffi:respond(Socket, Listen, Steps),
        wait_for_close(gen_tcp, Socket)
    end,
    gen_tcp:close(Listen);
run_server(Listen, Caller, Reference, {report, Behavior}) ->
    Caller ! {Reference, serve(Listen, Behavior)},
    second_connection(Listen);
run_server(Listen, _Caller, _Reference, Behavior) ->
    serve(Listen, Behavior),
    gen_tcp:close(Listen).


check_exchanges(Listen, Tls, Methods) ->
    maybe
        {ok, Name, First} ?= read_exchange(Listen, Tls, Methods),
        {ok, Name, Second} ?= read_exchange(Listen, Tls, Methods),
        true ?= First =/= Second,
        true ?= byte_size(First) =:= byte_size(Second),
        {ok, {Name, byte_size(First)}}
    else
        _ -> {error, <<"Expected two distinct nonces and the same mechanism">>}
    end.

read_exchange(Listen, Tls, Methods) ->
    maybe
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        try challenge_client(Socket, Tls, Methods)
        after gen_tcp:close(Socket)
        end
    end.

challenge_client(Socket, false, Methods) -> challenge(gen_tcp, Socket, Methods);
challenge_client(Socket, true, Methods) ->
    Options = [{certfile, "test/fixtures/ssl/server.crt"},
               {keyfile, "test/fixtures/ssl/server.key"}, {log_level, none}],
    maybe
        {ok, <<8:32,80877103:32>>} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, Session} ?= ssl:handshake(Socket, Options, ?WAIT),
        try challenge(ssl, Session, Methods)
        after ssl:close(Session)
        end
    end.

challenge(Module, Socket, Methods) ->
    maybe
        {ok, <<Size:32, 3:16, 0:16>>} ?= Module:recv(Socket, 8, ?WAIT),
        true ?= Size > 8 andalso Size < 65536,
        {ok, _Startup} ?= Module:recv(Socket, Size - 8, ?WAIT),
        ok ?= Module:send(Socket, <<"R", (8 + byte_size(Methods)):32, 10:32, Methods/binary>>),
        {ok, <<$p, Length:32>>} ?= Module:recv(Socket, 5, ?WAIT),
        true ?= Length > 4 andalso Length < 2048,
        {ok, Data} ?= Module:recv(Socket, Length - 4, ?WAIT),
        [Name, <<Count:32, Message:Count/binary>>] ?= binary:split(Data, <<0>>),
        [_Header, Nonce] ?= binary:split(Message, <<",r=">>),
        {ok, Name, base64:decode(Nonce)}
    end.

%% Accept one real login per prefix. End the stream at exactly the cut.
%% A single listening endpoint avoids allocating hundreds of listeners.
serve_prefixes(_Listen, Bytes, Size, _, _) when Size =:= byte_size(Bytes) -> ok;
serve_prefixes(Listen, Bytes, Size, Caller, Reference) ->
    maybe
        {ok, Socket} ?= receive_startup(Listen),
        ok ?= gen_tcp:send(Socket, binary:part(Bytes, 0, Size)),
        ok ?= gen_tcp:close(Socket),
        Caller ! {Reference, {prefix, {ok, Size}}},
        serve_prefixes(Listen, Bytes, Size + 1, Caller, Reference)
    else
        Failure ->
            Text = unicode:characters_to_binary(io_lib:format("~p", [Failure])),
            Caller ! {Reference, {prefix, {error, Text}}}
    end.

receive_startup(Listen) ->
    maybe
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        {ok, <<Length:32, 3:16, 0:16>>} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        true ?= Length > 8 andalso Length < 65536,
        {ok, _Settings} ?= gen_tcp:recv(Socket, Length - 8, ?WAIT),
        {ok, Socket}
    else
        _ -> {error, bad_startup}
    end.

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

listen(Caller, Reference, {default_recording, Bytes, Steps}) ->
    listen_on(Caller, Reference, {recording, Bytes, Steps}, 5432);
listen(Caller, Reference, Serve) ->
    listen_on(Caller, Reference, Serve, 0).

listen_on(Caller, Reference, Serve, Port) ->
    Options = [binary, {ip, {127,0,0,1}}, {active, false}, {reuseaddr, true}],
    case gen_tcp:listen(Port, Options) of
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

handle_socket(Socket, {fault, reset_after_query}) ->
    maybe
        ok ?= login(gen_tcp, Socket),
        {ok, _Query} ?= gen_tcp:recv(Socket, 0, ?WAIT),
        behave(Socket, reset)
    end;
handle_socket(Socket, {fault, {Action, Certificate, Key}}) ->
    Options = [{certfile, binary_to_list(Certificate)},
               {keyfile, binary_to_list(Key)}, {log_level, none}],
    maybe
        {ok, <<8:32,80877103:32>>} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, Session} ?= ssl:handshake(Socket, Options, ?WAIT),
        ok ?= login(ssl, Session),
        {ok, _Query} ?= ssl:recv(Session, 0, ?WAIT),
        interrupt_tls(Action, Socket, Session)
    end;
handle_socket(Socket, {scram_final, Final}) ->
    maybe
        {ok, <<Size:32, 3:16, _Minor:16>>} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        true ?= Size > 8 andalso Size < 65536,
        {ok, _Startup} ?= gen_tcp:recv(Socket, Size - 8, ?WAIT),
        ok ?= gen_tcp:send(Socket, <<"R", 23:32, 10:32, "SCRAM-SHA-256", 0, 0>>),
        {ok, First} ?= receive_response(Socket),
        [_Prefix, Nonce] ?= binary:split(First, <<",r=">>),
        Challenge = <<"r=", Nonce/binary, "peer,s=YWJjZA==,i=4096">>,
        ok ?= send_sasl(Socket, 11, Challenge),
        {ok, _Response} ?= receive_response(Socket),
        ok ?= send_sasl(Socket, 12, Final),
        {ok, wait_for_close(gen_tcp, Socket)}
    else
        _ -> {error, invalid_scram_exchange}
    end;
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
handle_socket(Socket, {byte_session, Query, Reply}) ->
    maybe
        {ok, <<Length:32, 3:16, 0:16>>} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        true ?= Length > 8 andalso Length < 65536,
        {ok, Options} ?= gen_tcp:recv(Socket, Length - 8, ?WAIT),
        true ?= lists:member(<<"client_encoding", 0, "SQL_ASCII">>,
                             startup_pairs(binary:split(Options, <<0>>, [global]))),
        ok ?= gen_tcp:send(Socket, <<"R", 8:32, 0:32, "Z", 5:32, "I">>),
        ok ?= driver_script_ffi:respond(Socket, none, [{describe_bytes, Query, Reply}]),
        {ok, wait_for_close(gen_tcp, Socket)}
    else
        _ -> {error, wrong_session_or_query}
    end;
handle_socket(Socket, {ssl_reply, Answer}) ->
    case gen_tcp:recv(Socket, 8, ?WAIT) of
        {ok, <<8:32, 1234:16, 5679:16>>} -> behave(Socket, {answer, Answer});
        _ -> {error, unexpected_ssl_request}
    end;
handle_socket(Socket, Behavior) ->
    maybe
        {ok, _Request} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        behave(Socket, Behavior)
    end.

startup_pairs([Key, Value | Rest]) ->
    [<<Key/binary, 0, Value/binary>> | startup_pairs(Rest)];
startup_pairs(_) -> [].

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
behave(Socket, reject_handshake) ->
    maybe
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, _Hello} ?= gen_tcp:recv(Socket, 0, ?WAIT),
        %% Fatal handshake_failure sent by the test TLS peer.
        behave(Socket, {answer, <<21, 3, 3, 0, 2, 2, 40>>})
    end;
behave(Socket, not_tls) ->
    maybe
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, _Hello} ?= gen_tcp:recv(Socket, 0, ?WAIT),
        behave(Socket, {answer, <<"this is not TLS">>})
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

%% Check a version 3 StartupMessage before confirming the login.
login(Module, Socket) ->
    maybe
        {ok, <<Size:32, 3:16, _Minor:16>>} ?= Module:recv(Socket, 8, ?WAIT),
        true ?= Size > 8 andalso Size < 65536,
        {ok, _Settings} ?= Module:recv(Socket, Size - 8, ?WAIT),
        Module:send(Socket, <<"R", 8:32, 0:32, "Z", 5:32, "I">>)
    else
        _ -> {error, bad_startup}
    end.

second_connection(Listen) ->
    case gen_tcp:accept(Listen, ?WAIT) of
        {ok, Socket} -> second_login(Socket);
        {error, _Reason} -> ok
    end,
    gen_tcp:close(Listen).

second_login(Socket) ->
    case login(gen_tcp, Socket) of
        ok -> wait_for_close(gen_tcp, Socket);
        {error, _Reason} -> gen_tcp:close(Socket)
    end.

%% This peer only handles a throwaway login on a loopback socket. It does
%% not retain authentication data or log any field of the responses.
receive_response(Socket) ->
    case gen_tcp:recv(Socket, 5, ?WAIT) of
        {ok, <<$p, Size:32>>} when Size > 4, Size =< 65536 ->
            gen_tcp:recv(Socket, Size - 4, ?WAIT);
        _ -> {error, missing_response}
    end.

send_sasl(Socket, Code, Data) ->
    gen_tcp:send(Socket, <<"R", (8 + byte_size(Data)):32, Code:32, Data/binary>>).

interrupt_tls(close_tls_after_query, _Socket, Session) ->
    ssl:close(Session),
    {ok, closed};
interrupt_tls(corrupt_record, Socket, Session) ->
    maybe
        ok ?= gen_tcp:send(Socket, <<23, 3, 3, 0, 5, "hello">>),
        {ok, wait_for_close(ssl, Session)}
    end.
