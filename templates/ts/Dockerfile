# Runs this project: its server, and the sidecar the server starts.
#
# The image holds a project that is already built. On the machine that
# builds the image:
#
#   npm install
#   tiger-web build src/
#   docker build -t myapp .
#
# Once, to make the database, and then to run the site on it:
#
#   docker run --rm -v myapp-data:/data myapp ./tigerweb/bin/tiger-web create /data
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
# container started without the volume stops, and says so. Shared memory between the server and the sidecar takes about
# 11 MB of /dev/shm (a container has 64 MB unless told otherwise).

FROM node:22-bookworm-slim

WORKDIR /app
COPY . .

EXPOSE 3000

# The server has no shutdown to run: it is stopped by killing it, and
# what it had acknowledged is on disk. Say so, or `docker stop` waits
# ten seconds before doing the same.
STOPSIGNAL SIGKILL

# --address=0.0.0.0 is every address of the container: on 127.0.0.1 the
# published port would reach nobody.
# The server applies the migrations the database lacks, then serves;
# they are compiled into it.
# It runs the command after `--` as its sidecar, restarts it if it dies,
# and tells it where to attach through SHM and SOCK. The command must
# become node itself (`exec`, no npx): the server pairs only the process
# it started.
CMD ["./tigerweb/bin/tiger-web", "start", "--address=0.0.0.0", "--port=3000", "--data=/data", "--", "sh", "-c", "exec node --import tsx node_modules/tigerweb-node/src/bin/tigerweb-sidecar.ts \"$SHM\" \"$SOCK\""]
