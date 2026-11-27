%% The parts of the bench that only Erlang can do: the clock, the BEAM
%% counts, the command line, external commands, and the terms of pgo.
-module(bench_ffi).

-export([
    monotonic_nanoseconds/0,
    beam_memory_bytes/0,
    process_count/0,
    port_count/0,
    message_queue_length/0,
    plain_arguments/0,
    run_executable/2,
    stop_process/2,
    row_field/2,
    inet_value/1,
    halt/1
]).

monotonic_nanoseconds() ->
    erlang:monotonic_time(nanosecond).

beam_memory_bytes() ->
    erlang:memory(total).

process_count() ->
    erlang:system_info(process_count).

port_count() ->
    erlang:system_info(port_count).

%% The number of messages that wait in the mailbox of the calling process.
message_queue_length() ->
    {message_queue_len, Length} = erlang:process_info(self(), message_queue_len),
    Length.

%% The arguments after `--` of `gleam run`, as UTF-8 binaries.
plain_arguments() ->
    [unicode:characters_to_binary(Argument) || Argument <- init:get_plain_arguments()].

%% Runs an executable from the PATH with its arguments, with no shell, and
%% waits for it to exit. Gives {some, {ExitStatus, Output}}, or none when
%% the PATH has no such executable.
run_executable(Name, Arguments) ->
    case os:find_executable(binary_to_list(Name)) of
        false ->
            none;
        Path ->
            Port = open_port(
                {spawn_executable, Path},
                [
                    {args, [binary_to_list(Argument) || Argument <- Arguments]},
                    exit_status,
                    stderr_to_stdout,
                    binary,
                    use_stdio
                ]
            ),
            {some, collect_output(Port, [])}
    end.

collect_output(Port, Chunks) ->
    receive
        {Port, {data, Chunk}} -> collect_output(Port, [Chunk | Chunks]);
        {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Chunks))}
    end.

%% Stops a process tree that is linked to the caller, for example the
%% supervisor of a pgo pool: unlinks it, asks it to shut down, and kills it
%% when it is still there after the timeout.
stop_process(Pid, TimeoutMilliseconds) ->
    unlink(Pid),
    Monitor = erlang:monitor(process, Pid),
    exit(Pid, shutdown),
    receive
        {'DOWN', Monitor, process, Pid, _} -> nil
    after TimeoutMilliseconds ->
        exit(Pid, kill),
        receive
            {'DOWN', Monitor, process, Pid, _} -> nil
        end
    end.

%% One field of a pgo row, which is a tuple, as a value that pgo can take
%% back as a parameter. Gives none when the row has no such field.
row_field(Row, Index) when is_tuple(Row), Index >= 0, Index < tuple_size(Row) ->
    {some, element(Index + 1, Row)};
row_field(_Row, _Index) ->
    none.

%% The pgo form of an inet address, from its text.
inet_value(Text) ->
    case inet:parse_address(binary_to_list(Text)) of
        {ok, Address} -> {some, Address};
        {error, _} -> none
    end.

halt(Status) ->
    erlang:halt(Status).
