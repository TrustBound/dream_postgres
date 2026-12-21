-module(pool_fault_ffi).
-export([interrupt/2]).

%% Use only the OTP tree owned by this test process. Do not inspect a
%% connection, driver record, process dictionary or private protocol.
%% Every step requires a unique live child whose parent is the previous
%% process. Fail closed on a different topology.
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
