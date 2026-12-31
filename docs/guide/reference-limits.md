# Every limit

<!-- Written by `./zig/zig build reference` from the table in
src/dte/limits.zig and src/limits_build.zig, whose values are the
constants themselves.
Do not edit: change the constant or its words there, and build this
page again. -->

Everything in the framework has a limit, and each is a number fixed
when the server is built. Going past one is refused whole, with
nothing applied and nothing cut: a build error where the build can
see it, an error at the call in the SDK, and the framework's failure
page from the server.

Each line is one limit: what it bounds, the number, one sentence of
why, and the constant's name in the framework's source, where the
whole reasoning is written beside it.

## Requests

- **A request's body, when the project sets no `body_max`:** 4,096 bytes (4
  KiB). The default of a project's own limit, which `body_max` in `.framework`
  sets. `body_max`
- **The least a project's `body_max` may be:** 1,024 bytes (1 KiB). A smaller
  limit refuses ordinary forms, and is far more likely a slip than a wish.
  `body_max_floor`
- **The most a project's `body_max` may be:** 65,535 bytes. A body's length is
  two bytes on the wire, so a longer one could not reach a handler.
  `body_max_ceiling`
- **A request's line and headers:** 8,192 bytes (8 KiB). A request with longer
  headers is refused, however its bytes arrive, and its sender told so.
  Nothing sets it. `max_header_size`
- **What a client may still send of a request over a limit and read the page
  that says so:** 67,108,864 bytes (64 MiB). It is read and dropped; past it
  the connection is cut, and the browser shows an error of its own.
  `refusal_bytes_max`
- **The time a client has to finish sending a request over a limit and read
  the page that says so:** 30 seconds. A connection held longer would be one
  fewer for everyone else. `refusal_time_max_ms`
- **Connections open at once:** 128. Every connection's buffers are allocated
  when the server starts. When all are taken, the one idle longest is closed
  for a client that waits; a request being sent or answered never is.
  `connections_max`
- **The time a request has to arrive, from its first byte to its last:** 20
  seconds. Past it the connection is closed and nothing has run; a byte now
  and then would otherwise hold a connection for good.
  `request_arrival_max_ms`
- **The time a connection stays open with no request on it:** 620 seconds.
  Longer than the proxies in front keep one, so that it is the proxy that ends
  it, not the server as a request is sent. `connection_idle_max_ms`
- **The least a client reads of an answer in every 30 s:** 16,384 bytes (16
  KiB). A slower one is cut off: about 500 bytes a second, a fifth of the
  slowest phone networks. `send_progress_bytes_min`
- **The time a handler has to answer one call (a route, a prefetch, a handle
  with its render):** 5 seconds. A handler runs synchronously and its process
  answers one call at a time, so a handler allowed longer would hold every
  request queued behind it. `sidecar_response_timeout_ms`
- **The time a request waits for its turn (a free slot, a sidecar that is
  starting, the mutation before it) before its last call to a handler:** 10
  seconds. Past it the request is told nothing was applied, and may be sent
  again; a request that waited longer would be answered after its visitor gave
  up. `request_deadline_ms`
- **Callers held while the server starts, or while every connection is
  taken:** 128. As many as there are connections: one more is not refused, and
  its own machine tries again after a second. `listen_backlog`
- **The time a server that is asked to stop (SIGTERM) answers the requests it
  holds, before it stops:** 5 seconds. It is the time a handler has to answer
  one call, so a request whose handler was running gets its answer; a second
  signal stops the server at once. `stop_wait_max_ms`
- **The time a server that is asked to stop still reads a connection kept open
  with no request on it:** 100 ms. A proxy that sends its next request as the
  server closes gets no answer for it; a request that comes in this time is
  answered, and its answer ends the connection. `stop_idle_grace_ms`
- **The time from a start until your handlers are ready, migrations not
  counted:** 30 seconds. Past it the server stops, with what the handlers
  said: they take up to a second, and ten times that on a cold disk.
  `first_start_max_ms`
- **The same time, after which the log says that your handlers are waited
  for:** 5 seconds. Handlers that failed say why at once. These run and are
  not ready: code that runs as a file loads waits for something.
  `first_start_said_ms`
- **The same under `--development`, which then answers, with failure pages:**
  10 seconds. It answers as soon as the handlers failed, too, so that a page
  says why. `first_start_development_max_ms`
- **One call to a handler (the request and the rows its prefetch read), and
  one answer (status, writes, dispatches and page):** 262,144 bytes (256 KiB).
  The query whose rows do not fit fails, and the request with it; an answer
  over it is refused whole. `frame_max`
- **An action's name:** 255 bytes. The build refuses a longer one, and a
  worker's failure action is sized to carry the longest. `operation_name_max`

## Pages

- **A page a handler renders:** 130,560 bytes. A page over a connection's own
  64 KiB borrows a 128 KiB buffer; a larger page fills a response the client
  waits on whole, so paginate. `http_response.page_max`
- **A live page, as one event of its stream:** 65,009 bytes. A stream never
  borrows a larger buffer: one per stream would be held for the stream's whole
  life. `stream_page_max`
- **Pieces a render writes on `page`:** 16. A render sends a picture, an
  instruction or two and a few values. `items_max`
- **The selector of `page.html(markup, { append: selector })` and
  `page.remove`:** 256 bytes. A selector names one element its page marked
  beforehand, by an id or a class. `selector_max`

## The size of a project

- **Actions of a project: those with a route, workers, their failure actions,
  crons, and every name since deleted or changed:** 1,000. Four times what one
  person holds in their head; each has a number in `operations.json` that is
  never given to another. `operations_max`
- **Different statuses a project's actions return, with `ok`:** 1,000. As many
  as the actions, so that every action can have a refusal of its own.
  `statuses_max`
- **Statuses one action returns, with `ok`:** 64. Each is an outcome its
  render has to put in words. `operation_statuses_max`
- **The path of a route's `// match`:** 256 bytes. Longer than an address a
  person reads. `route_pattern_max`
- **Parameters of one route: those of its path and its `// query` lines
  together:** 4. They are held in a fixed table; more is read from the
  request's body. `max_route_params`
- **The name a prefetch gives one of its queries:** 255 bytes. Its length is
  one byte on the wire. `prefetch_key_max`
- **Migrations of a project:** 1,000. One a week for 19 years.
  `migrations_max`
- **One migration, or `schema.sql`:** 1,048,576 bytes (1 MiB). A larger one is
  loading data, which is a worker's to do and not a step of every start.
  `migrations.file_size_max`
- **All migrations and `schema.sql` together:** 4,194,304 bytes (4 MiB). They
  are compiled into the server. `migrations.total_size_max`
- **Files of handlers the build reads:** 65,536. A file is named by a number
  of two bytes in what the build says. `files_max`
- **One file of handlers:** 1,048,576 bytes (1 MiB). Hundreds of actions fit;
  move some to a file of their own. `build_diagnostic.file_size_max`
- **The files of handlers and what they import from the project, together:**
  67,108,864 bytes (64 MiB). A project that reaches it imports code someone
  else wrote, which belongs in a package. `client_closure.bytes_max`

## A project's files

- **One file of a project's `assets/`:** 4,194,304 bytes (4 MiB). What a page
  should make a browser fetch in one piece; a larger file wants ranges and a
  server made for files, and the build refuses it by name. `file_size_max`
- **A project's files together, as they are served:** 16,777,216 bytes (16
  MiB). The files are compiled into the server and held in its memory; the
  build refuses a project over it, with the sizes. `files_size_max`
- **The files of a project's `assets/`:** 1,023. A project with more is
  serving a tree, not a page's files; the build refuses it. `assets_max`
- **A file's address: `/assets/`, its path, the digest and its extension:**
  256 bytes. A path under `assets/` of 200 bytes is deeper than any tree of a
  page's files; the build refuses a longer name. `path_size_max`
- **The directories under a project's `assets/`:** 4,096. Room for every file
  in a directory of its own; the build stops listing past it and names the
  directory it was listing. `assets_directories_max`
- **Entries under a project's `assets/`: files, directories, links and hidden
  files:** 16,384. Room for every file and directory and two hidden files
  beside each directory; the build stops listing past it and names the
  directory it was listing. `assets_entries_max`

## Database

- **Queries one prefetch declares:** 16. A page reads a few things; a prefetch
  that needs more is a design problem for the handler. `queries_max`
- **Queries of one prefetch the server runs before it calls the handler:** 4.
  A prefetch with more takes a second call to the handler and works the same;
  the build lists the requests that do. `queries_ahead_max`
- **Writes one handle makes:** 21. A handler that needs more is a design
  problem for the handler, not a cap to raise per project. `writes_max`
- **The SQL of one statement:** 4,096 bytes (4 KiB). The longest statement a
  handler writes by hand is far shorter. `sql_max`
- **Parameters of one statement:** 255. The count is one byte on the wire and
  in the log. `parameters_max`
- **Columns of a query's rows:** 32. A query of more fails. `columns_max`
- **A column's name in a query's rows:** 128 bytes. A longer name read from
  the database fails the query. `column_name_max`
- **One text or blob value, read or written:** 65,535 bytes. One limit for
  reading and writing, so that anything a write stores, a read returns.
  `cell_value_max`
- **The queries a prefetch declares when it runs (two trips), encoded: SQL and
  parameter values:** 131,072 bytes (128 KiB). Sixteen queries of the longest
  SQL, each with a 4,000-character search bound, fit. `declarations_max`
- **Free room on the database's disk:** 67,108,864 bytes (64 MiB). With less a
  start is refused, and the failure record is kept only when this much stays
  free after it. A running server refuses saves, and answers pages. `free_min`
- **Free room at which a running server that had too little saves again:**
  134,217,728 bytes (128 MiB). Twice the least, so that a disk that stays
  about there does not make it stop and go on every second. `free_resume`
- **How far the last save may be ahead of the clock:** 1 hour. Past it one of
  the two is wrong, and nothing is saved until the clock is set, or a person
  says that it is right (`start --clock-is-right`). `clock_ahead_max_ms`
- **The path of the folder `--data` names, as it is given, when the server
  starts the handlers' processes:** 94 bytes. Their socket is a file in that
  folder, and the system gives a socket's whole path 107 bytes. A longer one
  is refused at the start; a path counted from where the server is started is
  as good as a whole one. `data_folder.socket_folder_max`

## Workers

- **Workers in a project:** 256. A quarter of its actions; the server runs far
  fewer at once. `workers_max`
- **Actions one worker names, its failure action apart:** 32. Each is a way
  its work can turn out, and a provider's reply has a few.
  `worker_operations_max`
- **Workers one handle dispatches:** 4. A handle whose dispatches do not fit
  is refused, nothing applied. `dispatches_per_handle_max`
- **Workers dispatched by the action a worker names, or by its failure
  action:** 1. It takes the worker's place, so it never waits for room; more
  is a request's or a cron's to dispatch. `submitted_dispatches_max`
- **A worker's name:** 64 bytes. A handler's answer has room for the names it
  dispatches; the build refuses a longer one. `worker_name_max`
- **What a dispatch gives its worker: a 16-byte id, then its data as JSON:**
  4,096 bytes (4 KiB). The SDK refuses more at the call, where the server
  would refuse it at the answer. `worker_args_max`
- **The data a worker gives the action it names:** 4,096 bytes (4 KiB). It
  arrives as that action's body, so the project's `body_max` must hold it.
  `worker_result_max`
- **The body of a worker's failure action:** 9,652 bytes. The framework makes
  room for it whatever the project's `body_max`, so no setting changes for it.
  `worker_failure_body_max`
- **Queries one worker's run makes:** 64. A worker that asks for one more has
  failed. `worker_queries_max`
- **The least a worker's `// timeout` may be:** 1 second. The smallest the
  directive can say. `worker_timeout_min_ms`
- **The most a worker's `// timeout` may be:** 10 minutes. A running worker
  holds one of its places for as long as it runs, and a worker process, which
  every worker shares. `worker_timeout_max_ms`
- **The time a worker past its timeout has to stop before its process is
  killed:** 5 seconds. The patience the server has for any answer from handler
  code, one number. `worker_stop_grace_ms`
- **Each worker's places: its dispatches that wait, run, or wait for the
  action of their end, and the chains that began with one:** 16. A request's
  or a cron's handle that asks for a worker with no place left is refused,
  nothing applied; one worker's places are never another's.
  `worker_places_max`
- **Each worker's dispatches held past its places: their failure action was
  refused, or lost twice, and they wait for new handler code or a restart:**
  16. A failure action that is broken does not stop its worker at once; past
  these, held dispatches take its places. `held_max`
- **Times an action submitted for a dispatch may be lost (its process closed,
  its time ran out) before the loss is taken for its own doing:** 2. One loss
  can be an accident of a process many actions share; a second for the same
  dispatch is not. `submitted_lost_max`
- **Worker processes, when `--workers` is not given:** 6. One busy worker runs
  in 4 of them, and 2 are kept for the others' runs.
  `worker_processes_default`
- **Worker processes the third run of one worker, and each after it, leaves
  free; the second leaves one:** 2. So one worker whose service does not
  answer, or two, leave a process for the rest. `worker_processes_kept`
- **The most `--workers` may be:** 16. Each has its room in the workers'
  shared memory from the server's start, and is a runtime of the handlers'
  language. `worker_processes_max`

## Crons

- **Crons in a project:** 16. The server runs one cron at a time, so the last
  of them waits for all the others. `crons_max`
- **The least a cron's `// every` may be:** 1 second. The smallest the
  directive can say. `cron_interval_min_ms`
- **The most a cron's `// every` may be:** 1 day. The schedule is not kept
  across a restart, so a longer interval would promise a period the server
  does not keep. `cron_interval_max_ms`
- **The longest wait after a cron's run failed, unless its interval is
  longer:** 5 minutes. A cron whose cause has passed resumes within minutes,
  unattended. `cron_backoff_max_ms`

## Live pages

- **Live pages open at once:** 64. Half the connections, so streams can never
  shut out the requests the pages themselves make. `live_streams_max`
- **Live pages one visitor holds:** 4. A browser opens at most 6 connections
  to a host, and 2 are left for the page's own requests.
  `live_streams_per_visitor_max`
- **The least time between two renders of one live page:** 500 ms. A change is
  seen within half a second, about as soon as a reader notices.
  `live_render_gap_ms`
- **How long a live page's stream lasts before the browser opens it again:**
  10 minutes. Places rotate, and the visitor's cookie is read again when it
  reopens. `live_lifetime_ms`
- **The longest a live page's stream is silent:** 30 seconds. Proxies close a
  connection idle for long; this is half the shortest common idle limit.
  `live_heartbeat_ms`

## Files that people add

- **One file:** 16,777,216 bytes (16 MiB). A phone's photograph is 2 to 8 MB
  and a scanned contract under 10; what is larger is video, which is not
  offered. `pack_store.size_max`
- **The name a file is saved under, `page.pack(name, { download })`:** 100
  bytes. A file's name is seldom over 60 bytes, and an address carries it.
  `pack_download_max`
- **How long after it was allowed the upload of a file may begin:** 10
  minutes. A phone that lost its network for some minutes may go on; an upload
  that began in time is let finish. `pack_store.pass_ms`
- **How long after its upload began a file may be saved for the first time:**
  1 hour. A file that no action saves by then is nobody's, and may be deleted.
  `pack_store.claim_ms`
- **Files in one call's data, each a field of it (`ctx.packs`):** 8. A second
  try of the whole call, with files of the full size, still fits the 256 MiB
  recommended for one person's hour; more are several calls.
  `pack_fields.fields_max`
- **Files one handle deletes (`pack.delete`):** 16. Fewer than a handle's
  writes, so one that deletes the files of its rows still writes the rows;
  more are several actions. `pack_fields.deletes_max`
- **Days the bytes of a deleted file may be kept (`--pack-delete-days`):**
  3,650. Ten years, past any backup's age; more is never, which is said by not
  deleting. `server_packs_erase.days_max`
- **Files one visitor adds in an hour:** 128. Many more than anyone adds by
  hand; the next is refused, and the page is told how long to wait.
  `visitor_passes_max`
- **The least a start may let one person add in an hour
  (`--pack-hour-person`):** 16,777,216 bytes (16 MiB). One file of the largest
  size; with less it could never be added. How much a person, the site, and
  those who are not signed in may add is the owner's to say at the start.
  `person_bytes_min`
- **Files all visitors add in an hour:** 4,096. It bounds what strangers can
  have stored and never save. `passes_max`
- **Recommended for what everyone adds in an hour, together
  (`--pack-hour-site`):** 1,073,741,824 bytes (1024 MiB). 250 photos of 4 MiB.
  It bounds what you pay to store before a file nobody saved is deleted. The
  owner says it at the start; nothing is taken when none is.
  `pack_admission.Limits.recommended.site_bytes`
- **Recommended for what one visitor, or one signed-in person, adds in an hour
  (`--pack-hour-person`):** 268,435,456 bytes (256 MiB). Sixteen of the
  largest files, a quarter of the site's.
  `pack_admission.Limits.recommended.person_bytes`
- **Recommended for what everyone who is not signed in adds in an hour,
  together (`--pack-hour-strangers`):** 536,870,912 bytes (512 MiB). Half of
  the site's: the other half only signed-in people can use. Where nobody signs
  in, the same as the site's.
  `pack_admission.Limits.recommended.strangers_bytes`
- **The most a start may let a site take in an hour (`--pack-hour-site`):**
  68,719,476,736 bytes (65536 MiB). As many files as an hour takes, each of
  the largest size: more could never be added. Those who are not signed in
  have a part of the hour's files as of its bytes (`--pack-hour-strangers`).
  `site_bytes_max`

## Sessions

- **How long a sign-in lasts:** 30 days. A month is the longest a stolen copy
  of the cookie is good for even when no one revokes it. `session_lifetime_ms`
- **The key in `SECRET_KEY`, which signs cookies and seeds handlers'
  randomness:** 32 bytes. The server refuses to start with a key of any other
  length, and, unless it is given `--development`, without one. Handlers and
  workers are not given it. `auth_key_length`

## The failure record

- **Failures kept, when `.framework` says no `failures_max`:** 256. The newest
  are kept; each has its room reserved on the disk at start. `slots_default`
- **Records `kissly dev` keeps, calls and failures together:** 4,096.
  Successes share the ring there, so it is larger. `slots_development`
- **The most `failures_max` may be:** 16,384. It bounds the scan at start and
  the disk a server reserves. `slots_max`

## The tests of `kissly check`

- **Tests of a project, the files of `tests/`:** 1,000. More are refused and
  none is run, because a part run in silence would read as all of them.
  `tests_max`
- **One test's file:** 1,048,576 bytes (1 MiB). It is read into memory before
  it is run. `check_steps.file_size_max`
- **One file of kept rows, `tests/kept/*.sql`:** 1,048,576 bytes (1 MiB). A
  migration's own limit, as it is run where one is. A table's whole content is
  a backup, not a test's rows. `check_kept.file_size_max`
- **Steps of one test:** 1,000. Five times a run of 200 requests kept as a
  test. `steps_max`
- **Actions one step runs, crons among them, before it fails:** 800,000. Three
  crons of every ten seconds run 777,600 times in 30 days, the longest an
  `after` need pass to see a session end. That takes about two minutes.
  `step_operations_max`
- **The time one `after` lets pass:** 366 days. Longer than anything the
  framework keeps. `after_seconds_max`
- **Lists of steps of a project, the files `tests/*.steps`:** 100. Past that,
  tests are read by looking lists up. `lists_max`
- **The values one `plays` gives a list of steps:** 4,096 bytes (4 KiB). Each
  is written wherever the list uses it. `play_values_size_max`
- **People in one test:** 16. Each is a browser of its own; a story with more
  is not one a person follows. `people_max`
- **`$names` in one test:** 256. A run of 200 requests that each make a row
  needs 200. `names_max`
- **The `shows` and `hides` of one request:** 32. A test that needs more is
  checking a page whole. `page_lines_max`
- **The `->` under one step on a page, the requests one press sends:** 8. A
  button calls an action, or a few one after another; more is a loop.
  `page_answers_max`
- **The text a step presses or types, and the name of the field:** 1,024 bytes
  (1 KiB). What a person types in a field is a line; a longer text is a
  request's body. `page_text_size_max`
- **Rows one `expect` lists:** 64. A test that needs more says it with
  `count(*)` or `sum(...)`. `rows_max`
- **Values in one row of an `expect`:** 32. A longer line is past what a
  person compares. `check_steps.columns_max`
- **The tests of functions, the command `unit_tests` of `.framework`, all
  together:** 5 minutes. A function's test takes milliseconds: one in a loop
  that does not end is stopped, and fails. `check_units.timeout_ms_default`
- **What `check` shows of the output of that command when it fails, the end of
  it:** 16,384 bytes (16 KiB). Some 200 lines, and a test tool says what
  failed at its end. `check_units.output_kept_max`
