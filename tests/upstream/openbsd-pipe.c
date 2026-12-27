/* A pipe writer needs EV_EOF even when the reader closes a full pipe. */
#include <sys/types.h>
#include <sys/event.h>
#include <sys/time.h>
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static int check(int fill, int close_first)
{
    int fd[2], queue = kqueue();
    struct kevent change, event;
    const struct timespec timeout = { .tv_sec = 1 };
    char buf[1024] = {0};

    if (queue == -1 || pipe2(fd, O_NONBLOCK) == -1)
        err(1, "create queue and pipe");
    if (fill) {
        while (write(fd[1], buf, sizeof(buf)) > 0)
            continue;
        if (errno != EAGAIN)
            err(1, "fill pipe");
    }
    if (close_first && close(fd[0]) == -1)
        err(1, "close before registration");
    EV_SET(&change, fd[1], EVFILT_WRITE, EV_ADD, 0, 0, NULL);
    if (kevent(queue, &change, 1, NULL, 0, NULL) == -1)
        err(1, "register writer");
    if (!close_first && close(fd[0]) == -1)
        err(1, "close after registration");

    int n = kevent(queue, NULL, 0, &event, 1, &timeout);
    if (n == -1)
        err(1, "wait for writer");
    if (write(fd[1], buf, 1) != -1 || errno != EPIPE)
        errx(1, "expected EPIPE");
    int eof = n == 1 && event.filter == EVFILT_WRITE && (event.flags & EV_EOF);
    printf("%s pipe, reader closed %s registration, write returned EPIPE, %s\n",
           fill ? "full" : "empty", close_first ? "before" : "after",
           eof ? "received EV_EOF" : "missing EV_EOF");
    close(queue);
    close(fd[1]);
    return !eof;
}

int main(void)
{
    if (signal(SIGPIPE, SIG_IGN) == SIG_ERR)
        err(1, "ignore SIGPIPE");
    int failures = check(0, 0);
    failures += check(1, 1);
    failures += check(1, 0);
    return failures != 0;
}
