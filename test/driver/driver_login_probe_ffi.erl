-module(driver_login_probe_ffi).
-export([first_reply/4]).

%% This independent probe verifies the peer and the authentication method
%% selected by pg_hba.conf. It sends just StartupMessage, never a password.
%% The application opens its own public pool and verifies session state
%% from pg_stat_ssl on the same local server.
-define(WAIT, 3000).

first_reply(Port, Startup, Encryption, Ca) ->
    Opts = [binary, {active, false}],
    case gen_tcp:connect({127,0,0,1}, Port, Opts, ?WAIT) of
        {ok, Socket} ->
            try handshake(Socket, Startup, Encryption, Ca)
            after gen_tcp:close(Socket)
            end;
        {error, _Reason} -> {error, <<"Cannot reach the fixture">>}
    end.

handshake(Socket, Startup, plain, _Ca) -> read_first(gen_tcp, Socket, Startup, <<>>);
handshake(Socket, Startup, direct, Ca) -> read_tls(Socket, Startup, Ca);
handshake(Socket, Startup, negotiated, Ca) ->
    maybe
        ok ?= gen_tcp:send(Socket, <<8:32,80877103:32>>),
        {ok, <<"S">>} ?= gen_tcp:recv(Socket, 1, ?WAIT),
        read_tls(Socket, Startup, Ca)
    else
        _ -> {error, <<"The fixture refused TLS">>}
    end.

read_tls(Socket, Startup, Ca) ->
    Options = [{verify, verify_peer}, {cacertfile, binary_to_list(Ca)},
               {server_name_indication, "localhost"},
               {alpn_advertised_protocols, [<<"postgresql">>]}],
    maybe
        {ok, Secure} ?= ssl:connect(Socket, Options, ?WAIT),
        {ok, Certificate} ?= ssl:peercert(Secure),
        try read_first(ssl, Secure, Startup, Certificate)
        after ssl:close(Secure)
        end
    else
        _ -> {error, <<"Cannot verify the fixture certificate">>}
    end.

read_first(Module, Socket, Startup, Certificate) ->
    maybe
        ok ?= Module:send(Socket, Startup),
        {ok, <<$R, Size:32>>} ?= Module:recv(Socket, 5, ?WAIT),
        true ?= Size >= 8 andalso Size =< 2048,
        {ok, Reply} ?= Module:recv(Socket, Size - 4, ?WAIT),
        {ok, {Reply, Certificate}}
    else
        _ -> {error, <<"Missing authentication request">>}
    end.
