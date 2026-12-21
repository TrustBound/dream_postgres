-module(driver_listener_test_ffi).
-export([observe_worker/2, workers/1, schedule/3, with_pause/2, stop_connection_process/1,
         restart_first_child/1, first_child_restart/1]).

%% Observe only a new, linked application subtree started by this test.
%% Do not inspect the public handle, any private records or mailbox data.
observe_worker(Start, Stop) ->
    Before = children(self()),
    case Start() of
        {ok, Listener} ->
            maybe
                [Root] ?= children(self()) -- Before,
                [Session] ?= children(Root),
                [Worker] ?= children(Session),
                {ok, {Listener, Worker}}
            else
                _ ->
                    Stop(Listener),
                    {error, <<"Expected a single test-owned listener worker">>}
            end;
        Error -> Error
    end.

children(Parent) ->
    {links, Links} = process_info(Parent, links),
    [Pid || Pid <- Links, child_of(Pid, Parent)].

child_of(Pid, Parent) when is_pid(Pid), node(Pid) =:= node() ->
    process_info(Pid, parent) =:= {parent, Parent};
child_of(_, _) -> false.

%% The public child owns a pair of workers. Only one has a registered
%% name. Require a unique pair before delivering any process signal.
workers(Root) ->
    maybe
        [Sup] ?= supervised(Root),
        [A, B] ?= supervised(Sup),
        [Registry] ?= [Pid || Pid <- [A, B], is_registered(Pid)],
        [Session] = [A, B] -- [Registry],
        {ok, {Registry, Session}}
    else
        _ -> {error, <<"Expected one registered and one unnamed worker">>}
    end.

is_registered(Pid) ->
    case process_info(Pid, registered_name) of
        {registered_name, _} -> true;
        _ -> false
    end.

supervised(Root) ->
    [Pid || {_, Pid, _, _} <- supervisor:which_children(Root), child_of(Pid, Root)].

with_pause(Worker, Call) ->
    erlang:suspend_process(Worker),
    try Call()
    after erlang:resume_process(Worker)
    end.

schedule(Worker, Subscribe, Change) ->
    erlang:suspend_process(Worker),
    try
        {message_queue_len, Initial} = process_info(Worker, message_queue_len),
        Subscribe(),
        maybe
            {ok, Size} ?= wait_for_new_message(Worker, Initial),
            Change(),
            {ok, _} ?= wait_for_new_message(Worker, Size),
            {ok, nil}
        end
    after
        erlang:resume_process(Worker)
    end.

wait_for_new_message(Worker, Size) ->
    wait_until(Worker, Size, erlang:monotonic_time(millisecond) + 5000).

wait_until(Worker, Size, Deadline) ->
    Expired = erlang:monotonic_time(millisecond) >= Deadline,
    case {process_info(Worker, message_queue_len), Expired} of
        {{message_queue_len, N}, _} when N > Size -> {ok, N};
        {{message_queue_len, _}, false} ->
            receive after 1 -> wait_until(Worker, Size, Deadline) end;
        _ -> {error, <<"Expected another message on the suspended worker">>}
    end.

stop_connection_process(Pid) ->
    Monitor = erlang:monitor(process, Pid),
    exit(Pid, shutdown),
    receive
        {'DOWN', Monitor, process, Pid, _Reason} -> nil
    end.

%% Stops the first child of the supervisor and starts it again, as a
%% supervisor does after the child failed, and gives {ok, nil} once the new
%% child runs, or {error, Text}.
restart_first_child(Supervisor) ->
    case supervisor:terminate_child(Supervisor, 0) of
        ok -> restarted(supervisor:restart_child(Supervisor, 0));
        {error, Reason} -> {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.

restarted({ok, _Pid}) -> {ok, nil};
restarted({ok, _Pid, _Info}) -> {ok, nil};
restarted({error, Reason}) ->
    {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}.

%% The restart type of the first child of the supervisor, as a text, for
%% example <<"transient">>.
first_child_restart(Supervisor) ->
    case supervisor:get_childspec(Supervisor, 0) of
        {ok, #{restart := Restart}} -> {ok, atom_to_binary(Restart)};
        {error, Reason} ->
            {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.
