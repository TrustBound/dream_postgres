-module(driver_auth_peer_ffi).
-export([serve/3]).

%% A loopback-only PostgreSQL login for known test strings. Use OTP for
%% SCRAM-SHA-256 and the same fixed salt and work factor as RFC 7677.
%% Never log the transcript or include a credential in a test failure.
-define(WAIT, 4000).
-define(SALT, <<"W22ZaJ0SNY7soEsUEjb6gQ==">>).

serve(Listen, Mode, Expected) ->
    maybe
        ok ?= reference_exchange(),
        {ok, Socket} ?= gen_tcp:accept(Listen, ?WAIT),
        try connect(Socket, Mode, Expected)
        after gen_tcp:close(Socket)
        end
    end.

connect(Socket, {startup, Request, Challenge, Response, Ready}, _) ->
    maybe
        {ok, Request} ?= gen_tcp:recv(Socket, byte_size(Request), ?WAIT),
        ok ?= exchange(Socket, Challenge, Response),
        ok ?= gen_tcp:send(Socket, Ready),
        {ok, <<$X,4:32>>} ?= gen_tcp:recv(Socket, 5, ?WAIT),
        {ok, byte_size(Response)}
    else
        _ -> {error, invalid_login}
    end;
connect(Socket, Mode, Expected) when Mode =:= bound; Mode =:= unbound; Mode =:= long_nonce;
    Mode =:= rsa_legacy; Mode =:= rsa_pss; Mode =:= rsa_short; Mode =:= ec_short;
    Mode =:= ec_long; Mode =:= ed_issuer ->
    {Certificate, _} = certificate(Mode),
    Options = [{certfile, Certificate},
               {keyfile, "test/fixtures/ssl/server.key"}, {log_level, none}],
    maybe
        {ok, <<8:32,80877103:32>>} ?= gen_tcp:recv(Socket, 8, ?WAIT),
        ok ?= gen_tcp:send(Socket, <<"S">>),
        {ok, Session} ?= ssl:handshake(Socket, Options, ?WAIT),
        try login(ssl, Session, Mode, Expected)
        after ssl:close(Session)
        end
    end;
connect(Socket, Mode, Expected) ->
    login(gen_tcp, Socket, Mode, Expected).

exchange(_Socket, <<>>, <<>>) -> ok;
exchange(Socket, Challenge, Response) ->
    maybe
        ok ?= gen_tcp:send(Socket, Challenge),
        {ok, Response} ?= gen_tcp:recv(Socket, byte_size(Response), ?WAIT),
        ok
    end.

login(Module, Socket, Mode, Expected) ->
    {Methods, Header, Binding} = profile(Mode),
    maybe
        {ok, <<Length:32, 3:16, 0:16>>} ?= Module:recv(Socket, 8, ?WAIT),
        true ?= Length > 8 andalso Length < 65536,
        {ok, Startup} ?= Module:recv(Socket, Length - 8, ?WAIT),
        true ?= binary:match(Startup, <<"user",0,"fixture,=user",0>>) =/= nomatch,
        ok ?= auth(Module, Socket, 10, Methods),
        {ok, Data} ?= receive_message(Module, Socket),
        [Mechanism, _] = binary:split(Methods, <<0>>),
        [Mechanism, <<Size:32, Message:Size/binary>>] ?= binary:split(Data, <<0>>),
        Head = byte_size(Header),
        <<Header:Head/binary, Bare/binary>> ?= Message,
        <<"n=,r=", Nonce/binary>> ?= Bare,
        true ?= byte_size(Nonce) =:= 24,
        challenge(Module, Socket, Mode, Expected, {Bare, Nonce, Binding})
    else
        _ -> {error, invalid_opening}
    end.

certificate(rsa_legacy) -> {"test/fixtures/ssl/endpoint_rsa_sha1.crt", sha256};
certificate(rsa_pss) -> {"test/fixtures/ssl/endpoint_rsa_pss_sha384.crt", sha384};
certificate(ec_short) -> {"test/fixtures/ssl/endpoint_ecdsa_sha224.crt", sha224};
certificate(rsa_short) -> {"test/fixtures/ssl/endpoint_rsa_sha224.crt", sha224};
certificate(ec_long) -> {"test/fixtures/ssl/endpoint_ecdsa_sha384.crt", sha384};
certificate(ed_issuer) -> {"test/fixtures/ssl/endpoint_ed25519.crt", unsupported};
certificate(long_nonce) -> {"test/fixtures/ssl/endpoint_sha512.crt", sha512};
certificate(_) -> {"test/fixtures/ssl/server.crt", sha256}.

profile(ed_issuer) ->
    {<<"SCRAM-SHA-256-PLUS", 0, "SCRAM-SHA-256", 0, 0>>,
     <<"p=tls-server-end-point,,">>, <<>>};
profile(Mode) when Mode =:= bound; Mode =:= long_nonce;
    Mode =:= rsa_legacy; Mode =:= rsa_pss; Mode =:= rsa_short; Mode =:= ec_short;
    Mode =:= ec_long ->
    Header = <<"p=tls-server-end-point,,">>,
    {Certificate, Algorithm} = certificate(Mode),
    {ok, Pem} = file:read_file(Certificate),
    [{'Certificate', Der, _}|_] = public_key:pem_decode(Pem),
    Hash = crypto:hash(Algorithm, Der),
    {<<"SCRAM-SHA-256-PLUS", 0, "SCRAM-SHA-256", 0, 0>>,
     Header, <<Header/binary, Hash/binary>>};
profile(unbound) -> {<<"SCRAM-SHA-256",0,0>>, <<"y,,">>, <<"y,,">>};
profile(_) -> {<<"SCRAM-SHA-256",0,0>>, <<"n,,">>, <<"n,,">>}.

challenge(Module, Socket, early_success, _, {_, Nonce, _}) ->
    ok = auth(Module, Socket, 11, first(extend(plain, Nonce), <<>>)),
    {ok, _} = receive_message(Module, Socket),
    auth(Module, Socket, 0, <<>>);
challenge(Module, Socket, echo_nonce, _, {_, Nonce, _}) ->
    ok = auth(Module, Socket, 11, first(Nonce, <<>>)),
    {echo, Nonce};
challenge(Module, Socket, Mode, Expected, {Bare, Nonce, Binding}) ->
    ServerNonce = extend(Mode, Nonce),
    Challenge = first(ServerNonce, extension(Mode, extend_first)),
    Prefix = <<"c=", (base64:encode(Binding))/binary, ",r=", ServerNonce/binary>>,
    Message = <<Bare/binary, ",", Challenge/binary, ",", Prefix/binary>>,
    maybe
        ok ?= auth(Module, Socket, 11, Challenge),
        {ok, Final} ?= receive_message(Module, Socket),
        {ok, Signature} ?= verify(Expected, Message, Prefix, Final),
        Suffix = extension(Mode, extend_final),
        ok ?= auth(Module, Socket, 12, <<"v=", Signature/binary, Suffix/binary>>),
        ok ?= Module:send(Socket, <<"R", 8:32, 0:32, "Z", 5:32, "I">>),
        {ok, <<$X, 4:32>>} ?= Module:recv(Socket, 5, ?WAIT),
        {ok, byte_size(Final)}
    else
        _ -> {error, invalid_exchange}
    end.

extend(Mode, Nonce) when Mode =:= long_nonce; Mode =:= long_plain ->
    <<Nonce/binary, (binary:copy(<<"a">>, 848 - byte_size(Nonce)))/binary>>;
extend(_, Nonce) -> <<Nonce/binary, "%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0">>.

extension(Mode, Mode) -> <<",x=later-extension">>;
extension(_, _) -> <<>>.

first(Nonce, Suffix) ->
    <<"r=", Nonce/binary, ",s=", (?SALT)/binary, ",i=4096", Suffix/binary>>.

auth(Module, Socket, Code, Payload) ->
    Module:send(Socket, <<"R", (8 + byte_size(Payload)):32, Code:32, Payload/binary>>).

receive_message(Module, Socket) ->
    maybe
        {ok, <<$p, Size:32>>} ?= Module:recv(Socket, 5, ?WAIT),
        true ?= Size > 4 andalso Size < 2048,
        Module:recv(Socket, Size - 4, ?WAIT)
    end.

verify(Expected, Message, Prefix, Final) ->
    Salted = crypto:pbkdf2_hmac(sha256, Expected, base64:decode(?SALT), 4096, 32),
    Client = mac(Salted, <<"Client Key">>),
    Signature = mac(crypto:hash(sha256, Client), Message),
    Proof = base64:encode(crypto:exor(Client, Signature)),
    Reply = <<Prefix/binary, ",p=", Proof/binary>>,
    case crypto:hash_equals(Reply, Final) of
        true -> {ok, base64:encode(mac(mac(Salted, <<"Server Key">>), Message))};
        false -> {error, unexpected_response}
    end.

mac(Key, Message) -> crypto:mac(hmac, sha256, Key, Message).

%% Keep the independent verifier tied to RFC 7677 section 3. The
%% PostgreSQL client uses a fresh nonce and an empty SCRAM user name.
reference_exchange() ->
    Bare = <<"n=user,r=rOprNGfwEbeRWgbNEkqO">>,
    Nonce = <<"rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0">>,
    Challenge = first(Nonce, <<>>),
    Prefix = <<"c=biws,r=", Nonce/binary>>,
    Message = <<Bare/binary, ",", Challenge/binary, ",", Prefix/binary>>,
    Final = <<Prefix/binary, ",p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=">>,
    case verify(<<"pencil">>, Message, Prefix, Final) of
        {ok, <<"6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=">>} -> ok;
        _ -> {error, invalid_reference}
    end.
