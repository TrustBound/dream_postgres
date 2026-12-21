-module(start_gate_ffi).
-export([during_start/2, observe/3, launch/1]).

%% Trace only process creation for a fresh caller owned by this test.
%% No calls, process records, application messages or names are read.
during_start(Action, Start) ->
    {Gate, Ref} = spawn_opt(?MODULE, observe, [self(), Action, Start],
                            [monitor, {priority, high}]),
    receive
        {Gate, Result} ->
            demonitor(Ref, [flush]),
            Result;
        {'DOWN', Ref, process, Gate, Why} ->
            problem(Why)
    after 12000 ->
        exit(Gate, kill),
        demonitor(Ref, [flush]),
        problem(no_gate_reply)
    end.

observe(Test, Action, Start) ->
    process_flag(trap_exit, true),
    Result = attempt(Action, Start, 8),
    Test ! {self(), Result}.

attempt(_, _, 0) ->
    problem(no_unscheduled_child);
attempt(Action, Start, Left) ->
    Caller = spawn_opt(?MODULE, launch, [self()], [link, {priority, low}]),
    erlang:trace(Caller, true, [procs]),
    Caller ! {self(), Start},
    Result = receive
        {trace, Caller, spawn, Child, _} -> interrupt(Caller, Child, Action);
        {'EXIT', Caller, Why} -> problem(Why)
    after 1000 ->
        problem(no_child)
    end,
    exit(Caller, kill),
    case Result of
        missed -> attempt(Action, Start, Left - 1);
        _ -> Result
    end.

launch(Gate) ->
    process_flag(trap_exit, true),
    receive
        {Gate, Start} -> Gate ! {self(), Start()}
    end.

interrupt(Caller, Child, Action) ->
    case pause(Child) of
        true ->
            try
                before_initialisation(Caller, Child, Action)
            after
                resume(Child)
            end;
        false -> missed
    end.

pause(Child) ->
    try erlang:suspend_process(Child)
    catch error:badarg -> false
    end.

resume(Child) ->
    try erlang:resume_process(Child)
    catch error:badarg -> ok
    end.

%% A new process can consume a few scheduler reductions before it
%% executes user code. Retry setup only if it already ran, never on
%% the basis of the result of a call.
before_initialisation(Caller, Child, Action) ->
    case process_info(Child, [parent, reductions]) of
        [{parent, Caller}, {reductions, N}] when N < 5 -> deliver(Caller, Child, Action);
        _ -> missed
    end.

deliver(Caller, Registry, Action) when Action =:= stall_session; Action =:= stop_session ->
    true = erlang:suspend_process(Caller),
    Result = try watch_session(Registry, Action)
             after resume(Caller)
             end,
    case Result of
        ok -> await_reply(Caller);
        Error -> Error
    end;
deliver(Caller, Child, terminate) ->
    signal(Caller, Child, kill);
deliver(Caller, Child, abnormal) ->
    signal(Caller, Child, <<"boom">>);
deliver(Caller, _, stall) ->
    await_reply(Caller).

signal(Caller, Child, Reason) ->
    case await_monitor(Child, Caller, 200) of
        ok ->
            exit(Child, Reason),
            await_reply(Caller);
        Error -> Error
    end.

await_monitor(_, _, 0) -> problem(no_monitor);
await_monitor(Worker, Parent, Attempts) ->
    {monitored_by, Observers} = process_info(Worker, monitored_by),
    case lists:member(Parent, Observers) of
        true -> ok;
        false ->
            receive after 1 -> await_monitor(Worker, Parent, Attempts - 1) end
    end.

watch_session(Registry, Action) ->
    erlang:trace(Registry, true, [procs]),
    Ref = monitor(process, Registry),
    erlang:resume_process(Registry),
    Result = receive
        {trace, Registry, spawn, Session, _} ->
            pause_session(Registry, Session, Ref, Action)
    after 1000 -> problem(no_session)
    end,
    demonitor(Ref, [flush]),
    Result.

pause_session(Registry, Session, Ref, Action) ->
    case pause(Session) of
        false -> missed;
        true ->
            try
                case process_info(Session, [parent, reductions]) of
                    [{parent, Registry}, {reductions, N}] when N < 5 ->
                        interrupt_session(Action, Registry, Session, Ref);
                    _ -> missed
                end
            after
                resume(Session)
            end
    end.

interrupt_session(stop_session, Registry, Session, Ref) ->
    maybe
        ok ?= await_monitor(Session, Registry, 200),
        exit(Session, kill),
        await_registry(Registry, Ref)
    end;
interrupt_session(stall_session, Registry, _, Ref) ->
    await_registry(Registry, Ref).

await_registry(Registry, Ref) ->
    receive
        {'DOWN', Ref, process, Registry, _Reason} -> ok
    after 1000 -> problem(no_registry_exit)
    end.

await_reply(Caller) ->
    receive
        {Caller, Result} -> {ok, Result};
        {'EXIT', Caller, Why} -> problem(Why)
    after 7000 -> problem(no_start_reply)
    end.

problem(Reason) ->
    {error, iolist_to_binary(io_lib:format("Startup scheduling failed: ~p", [Reason]))}.
