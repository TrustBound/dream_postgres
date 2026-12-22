-module(pool_fault_ffi).
-export([raise_checkout_error/1, catch_checkout_error/1,
         with_session/2, read_supervisors/1, interrupt/2, swap/3, run_checkout/2]).

%% Recover only the error raised by this test after the transaction began.
%% Returning normally would hide the loss of the caller's original error.
raise_checkout_error(Backend) ->
    erlang:error({checkout_interrupted, Backend}).

catch_checkout_error(Run) ->
    try Run() of
        {error, Reason} -> {error, Reason};
        {ok, _} -> {error, <<"Expected the original checkout error">>}
    catch
        error:{checkout_interrupted, Backend} -> {ok, Backend}
    end.

%% Use only the OTP tree owned by this test process. Do not inspect a
%% connection, driver record, process dictionary or private protocol.
%% Every step requires a unique live child whose parent is the previous
%% process. Fail closed on a different topology.
with_session(Root, Run) ->
    maybe
        true ?= child_of(Root, self()),
        [Manager] ?= workers(Root),
        [Supervisor] ?= [Pid || Pid <- children(Manager), supervisor_process(Pid)],
        [Worker] ?= workers(Supervisor),
        [Session] ?= children(Worker),
        {ok, run_guarded(Session, Run)}
    else
        _ -> {error, <<"Expected one linked test session">>}
    end.

read_supervisors(Root) ->
    maybe
        true ?= child_of(Root, self()),
        [Manager] ?= workers(Root),
        [Supervisor] ?= [Pid || Pid <- children(Manager), supervisor_process(Pid)],
        {ok, iolist_to_binary([driver_parity_ffi:printed_status(Pid)
                              || Pid <- [Root, Supervisor]])}
    else
        _ -> {error, <<"Expected test-owned OTP supervisors">>}
    end.

run_guarded(Pid, Run) ->
    try Run(Pid)
    after
        case process_info(Pid, status) of
            {status, suspended} -> erlang:resume_process(Pid);
            _ -> ok
        end
    end.

interrupt(Root, Target) ->
    maybe
        true ?= child_of(Root, self()),
        [Manager] ?= workers(Root),
        [Supervisor] ?= [Pid || Pid <- children(Manager), supervisor_process(Pid)],
        interrupt_child(Target, Manager, Supervisor)
    else
        _ -> {error, <<"Expected a test-owned OTP supervisor with one worker">>}
    end.

interrupt_child(branch, Manager, Supervisor) ->
    Ref = monitor(process, Manager),
    exit(Supervisor, kill),
    await_exit(Ref, Manager);
interrupt_child(Target, _Manager, Supervisor) ->
    case workers(Supervisor) of
        [Worker] -> stop_worker(Target, Worker);
        _ -> {error, <<"Expected one managed worker under the test supervisor">>}
    end.

stop_worker(worker, Worker) ->
    terminate(Worker, abrupt);
stop_worker(Target, Worker) ->
    case children(Worker) of
        [Child] -> terminate(Child, Target);
        _ -> {error, <<"Expected one linked child of the managed worker">>}
    end.

terminate(Pid, Target) ->
    Ref = monitor(process, Pid),
    stop_process(Target, Pid),
    await_exit(Ref, Pid).

stop_process(abrupt, Pid) -> exit(Pid, kill);
stop_process(shutdown, Pid) -> exit(Pid, shutdown).

await_exit(Ref, Pid) ->
    receive
        {'DOWN', Ref, process, Pid, Reason} -> {ok, Reason}
    after 4000 ->
        demonitor(Ref, [flush]),
        {error, <<"The selected process did not exit">>}
    end.

workers(Parent) ->
    [Pid || {_, Pid, worker, _} <- supervisor:which_children(Parent),
            child_of(Pid, Parent)].

children(Parent) ->
    case process_info(Parent, links) of
        {links, Links} -> [Pid || Pid <- Links, child_of(Pid, Parent)];
        undefined -> []
    end.

child_of(Pid, Parent) when is_pid(Pid), node(Pid) =:= node() ->
    process_info(Pid, parent) =:= {parent, Parent};
child_of(_, _) -> false.

supervisor_process(Pid) ->
    case proc_lib:initial_call(Pid) of
        {supervisor, _, _} -> true;
        _ -> false
    end.

%% Pause the test caller with a response waiting in its mailbox. Switch
%% the application child behind the public name before the caller resumes.
%% Synchronise only on queue lengths, without inspecting or fabricating
%% messages. The callback owns its own supervisor and all replacement work.
swap(Root, Call, Replace) ->
    maybe
        true ?= child_of(Root, self()),
        [Manager] ?= workers(Root),
        {ok, Caller, Ref} ?= start_paused(Manager, Call),
        resume_after_replacement(Caller, Ref, Replace)
    else
        {error, _} = Error -> Error;
        _ -> {error, <<"No uniquely owned pool for the scheduling test">>}
    end.

run_checkout(Parent, Call) ->
    Parent ! {self(), Call()}.

start_paused(Manager, Call) ->
    erlang:suspend_process(Manager),
    try
        {Caller, Ref} = spawn_monitor(?MODULE, run_checkout, [self(), Call]),
        case pending(Manager) of
            ok ->
                erlang:suspend_process(Caller),
                {ok, Caller, Ref};
            Error ->
                exit(Caller, kill),
                demonitor(Ref, [flush]),
                Error
        end
    after
        erlang:resume_process(Manager)
    end.

resume_after_replacement(Caller, Ref, Replace) ->
    Replacement =
        try
            case pending(Caller) of
                ok -> Replace();
                Error -> Error
            end
        after
            erlang:resume_process(Caller)
        end,
    {ok, {await_result(Caller, Ref), Replacement}}.

await_result(Caller, Ref) ->
    receive
        {Caller, Result} ->
            demonitor(Ref, [flush]),
            {ok, Result};
        {'DOWN', Ref, process, Caller, _} ->
            {error, <<"Checkout process stopped before returning">>}
    after 2000 ->
        exit(Caller, kill),
        demonitor(Ref, [flush]),
        {error, <<"Checkout did not resume after replacement">>}
    end.

pending(Pid) ->
    wait_for_mail(Pid, erlang:monotonic_time(millisecond) + 1000).

wait_for_mail(Pid, Deadline) ->
    Expired = erlang:monotonic_time(millisecond) >= Deadline,
    case {process_info(Pid, message_queue_len), Expired} of
        {{message_queue_len, N}, _} when N > 0 -> ok;
        {{message_queue_len, 0}, false} ->
            receive after 1 -> wait_for_mail(Pid, Deadline) end;
        _ -> {error, <<"No pending application request or reply">>}
    end.
