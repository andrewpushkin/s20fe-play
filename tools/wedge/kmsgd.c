// kmsgd PORT : a log channel that survives memory thrash. Locks itself in RAM, runs SCHED_FIFO,
// waits for one TCP client, then streams new kernel log records (/dev/kmsg) to it, plus a
// "T <uptime> avail=<MB> swapfree=<MB>" line every second. Needs root.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static long meminfo(int fd, const char *key)
{
	static char buf[4096];
	ssize_t n = pread(fd, buf, sizeof(buf) - 1, 0);
	char *p;

	if (n <= 0)
		return -1;
	buf[n] = 0;
	p = strstr(buf, key);
	return p ? atol(p + strlen(key)) / 1024 : -1;
}

int main(int argc, char **argv)
{
	struct sched_param sp = { .sched_priority = 50 };
	struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(argc > 1 ? atoi(argv[1]) : 9999) };
	static char rec[8192], line[256];
	int one = 1, ls, c, k, mi;

	ls = socket(AF_INET, SOCK_STREAM, 0);
	setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
	if (bind(ls, (void *)&a, sizeof(a)) || listen(ls, 1)) { perror("bind/listen"); return 1; }
	k = open("/dev/kmsg", O_RDONLY | O_NONBLOCK);
	mi = open("/proc/meminfo", O_RDONLY);
	if (k < 0 || mi < 0) { perror("open"); return 1; }
	lseek(k, 0, SEEK_END);
	if (mlockall(MCL_CURRENT | MCL_FUTURE)) perror("mlockall");
	if (sched_setscheduler(0, SCHED_FIFO, &sp)) perror("sched_setscheduler");
	fprintf(stderr, "kmsgd: waiting on port %d\n", ntohs(a.sin_port));
	c = accept(ls, NULL, NULL);
	setsockopt(c, IPPROTO_TCP, 1 /* TCP_NODELAY */, &one, sizeof(one));
	for (;;) {
		struct pollfd p = { .fd = k, .events = POLLIN };
		struct timespec t;
		ssize_t n;
		int len;

		poll(&p, 1, 1000);
		while ((n = read(k, rec, sizeof(rec))) > 0)
			if (write(c, rec, n) < 0) return 0;
		if (n < 0 && errno == EPIPE) lseek(k, 0, SEEK_END);	/* overrun: skip ahead */
		clock_gettime(CLOCK_MONOTONIC, &t);
		len = snprintf(line, sizeof(line), "T %ld avail=%ld swapfree=%ld\n", (long)t.tv_sec,
			       meminfo(mi, "MemAvailable:"), meminfo(mi, "SwapFree:"));
		if (write(c, line, len) < 0) return 0;
	}
}
