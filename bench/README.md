# dream_postgres bench

This Gleam project compares two stacks on one local PostgreSQL server, and soaks the new stack. It is not part of the package and is never published.

- Old stack: pog over pgo, at the versions that `proxy/manifest.toml` locks (pog commit `c4b89d320942813e4b14e22ed2507e67788755ea`, pgo 0.20.0).
- New stack: the driver of this repository (`src/dream_postgres/driver`), as a path dependency.

The workload comes from the recorded queries of the proxy tests.

## The disk rule

Before you start the server, and before each part, look at the free disk space:

```sh
df -h .
```

If the free space is under 5 GB, stop. Do not start the server or a part.

## The server

The bench uses one server, the service `bench-postgres` of `bench/docker-compose.yml`, on port 5450. The image `dream-test-postgres:16` must exist already.

Start it from the repository root:

```sh
docker compose -p dream_postgres_test -f bench/docker-compose.yml up -d --wait bench-postgres
```

Remove it, with its data volume, with this command only:

```sh
docker compose -p dream_postgres_test -f bench/docker-compose.yml rm -s -f -v bench-postgres
```

Never use `down` for this project. The driver-16 to driver-19 servers of the root `docker-compose.yml` run in the same project, and `down` can stop them. Compose can warn about "orphan containers" for these servers. Ignore the warning, and never add `--remove-orphans`.

## The parts, in order

Run each command from the `bench` folder. Each part needs the server and the parts before it.

1. Apply the proxy migrations:

   ```sh
   gleam run -- migrate ../../proxy/sql/migrations
   ```

2. Make the workload file. The seed sets every generated value:

   ```sh
   mkdir -p output
   gleam run -- make-workload ../../proxy/test/fixtures/db output/workload.jsonl 831
   ```

3. Replay the workload on both stacks. This takes about 100 minutes: 4 caller counts, 5 runs, 2 stacks, 150 seconds each.

   ```sh
   gleam run -- replay output/workload.jsonl output/replay-results.jsonl
   ```

4. Measure the hop:

   ```sh
   gleam run -- hop output/hop-results.json
   ```

5. Soak the new stack for 60 minutes. The soak restarts the bench container and cuts its network, so run nothing else on the bench server at the same time:

   ```sh
   gleam run -- soak 831 output/soak-results.json
   ```

The paths assume that the proxy checkout is next to this repository. The `output` folder is not in git.

## What each part does

### The workload maker

The maker uses method C: generated values, the pgbench way.

- It sends a Describe for each distinct statement to the server, and reads the parameter types from the driver's type catalog.
- It walks each fixture file in order. A `TRUNCATE` becomes a reset step.
- A `uuid` or integer parameter takes a value that an earlier row of the same file returned, when one fits its type. The newest value comes first.
- Each other parameter gets a value from the seed.
- A statement that the server refuses, or that has a type the maker cannot fill (for example `vector`), becomes a skipped step.

The workload file is JSON lines. The first line is the header with the method and the seed. Each other line is one session: the steps of one fixture file. Each parameter has its type, its value and the source of the value: `generated`, `reused` or `recorded`. A later maker with recorded values writes the same format, so the runners do not change.

### The replay runner

- Each stack uses a pool of 5, with 1, 8, 32 and 64 callers.
- Each measurement has 30 seconds of warm-up and 120 measured seconds. It runs 5 times, old and new in turn.
- Before each measurement, the runner empties the tables, as the proxy tests do between tests.
- A session runs on one held connection, in a transaction that is rolled back at its end. Thus each session starts from empty tables, and the fixed values never collide with an earlier pass.
- A step that the recording saw fail runs in a savepoint. After any other failure, the runner rolls back and begins a new transaction.
- A reused parameter takes the field that its row returned in this replay, not the recorded value.
- The runner measures queries per second, and p50, p95 and p99 latency from histogram buckets.
- It samples the BEAM memory, process count and port count each second.
- It counts the results that match the recorded row count, for each stack.

Each measurement is one JSON line of the results file.

### The hop measure

- Measure 1 times `connection.transaction_status` 1,000,000 times from one caller. Then it times the same call again while a second caller keeps the connection process busy with `SELECT 1`.
- Measure 2 times `SELECT 1` 1,000,000 times on one connection with no pool, on each stack. The old stack runs it inside `pog.transaction` on a pool of 1, so no call goes through the pool's checkout. Both stacks run the loop in one transaction that is rolled back.

### The soak

- Load: 500 queries a second from 32 callers, on a pool of 5. Each query selects its own sequence number back.
- Each caller counts exactly one outcome for each query, and makes sure that each result carries its own number. At its end, it counts the messages that are left in its mailbox.
- An audit-shaped writer inserts 20 rows a second, each with a unique id, into `bench_audit`.
- Faults from the seed: a `docker restart` every 10 minutes, a network disconnect of 20 seconds every 7 minutes, a `pg_terminate_backend` every 2 minutes, and a `pg_sleep` past the deadline on 1 query in 1,000.
- Samples every 10 seconds: BEAM memory, processes and ports, and the server's client backends.

The pass rule applies to each of the four series. The minute-60 value must be within 5% of the minute-10 value. The least-squares slope over minutes 10 to 60 must be under 1% for each 10 minutes. After the load, each insert that worked must be in the table exactly once. For each insert that failed, the soak records whether the row is absent or present once.

The docker commands name only the bench service: the container `dream_postgres_bench_postgres` and its network `dream_postgres_bench`.

## The unit tests

The unit tests need no server:

```sh
gleam test
```

## The dependencies

The `manifest.toml` locks the versions. The `build` folder is not in git. To avoid Hex, copy the packages from a checkout that has them, for example `proxy/build/packages` for pog, pgo, pg_types, backoff and opentelemetry_api.
