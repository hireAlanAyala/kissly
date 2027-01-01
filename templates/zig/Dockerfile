# Runs this project: its server, and the program of its actions, which
# the server starts.
#
# The image holds a project that is already built. On the machine that
# builds the image:
#
#   kissly build
#   docker build -t myapp .
#
# Once, to make the database, and then to run the site on it:
#
#   docker run --rm -v myapp-data:/data myapp ./framework/bin/server create --data=/data
#   docker run -p 127.0.0.1:3000:3000 -v myapp-data:/data -e SECRET_KEY=<32 bytes> \
#       --security-opt seccomp=unconfined myapp
#
# The port is published to this machine alone, for a proxy on it that
# speaks https. With -p 3000:3000 everybody reaches the server, past a
# firewall such as ufw too: Docker sends that traffic around it.
#
# The server does its network I/O through io_uring, which the default
# seccomp profile of Docker and Podman does not let a container use.
# Without the option above the server says so and exits. (A profile
# that allows io_uring_setup, io_uring_enter and io_uring_register is
# the narrower way to say the same.)
#
# The server is compiled for the machine that builds it, so build where
# the CPU is the same kind as where the container runs, and on Linux
# with glibc (this image is Debian).
#
# The database and its write-ahead log are in /data: keep that on a
# volume. The server starts only on a database that `create` made: a
# container started without the volume stops, and says so. Shared
# memory between the server and the processes that run the actions
# takes about 11 MB of /dev/shm (a container has 64 MB unless told
# otherwise).

FROM debian:bookworm-slim

WORKDIR /app
COPY . .

EXPOSE 3000

# `docker stop` sends SIGTERM: the server answers the requests it holds,
# for at most 5 seconds, and stops. Docker waits 10 before it kills; do
# not give it less than 6 (`docker stop --time`). A kill is safe all the
# same: what the server had acknowledged is on disk.

# --address=0.0.0.0 is every address of the container: on 127.0.0.1 the
# published port would reach nobody.
# The server applies the migrations the database lacks, then serves;
# they are compiled into it.
# It starts the processes that run the actions, which are the program
# `kissly build` made beside it, and starts one again when it dies.
CMD ["./framework/bin/server", "start", "--address=0.0.0.0", "--port=3000", "--data=/data"]
