// memchurn CYCLES NBUF MB : the CPU-only control for clstress. Each cycle mallocs NBUF blocks of
// MB megabytes, writes every page, reads one value back from each, and frees them all.
// MODE "half" fills each 64-byte line with 32 random bytes and 32 zeros (~2:1 for zram);
// the default fills a constant byte.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
int main(int argc, char **argv)
{
	int cycles = argc > 1 ? atoi(argv[1]) : 100, nbuf = argc > 2 ? atoi(argv[2]) : 72;
	size_t bytes = (size_t)(argc > 3 ? atol(argv[3]) : 64) << 20;
	int half = argc > 4 && !strcmp(argv[4], "half");
	unsigned long long x = 88172645463325252ULL;
	char **b = calloc(nbuf, sizeof(*b));
	printf("memchurn: %d cycles x %d x %zu MB%s\n", cycles, nbuf, bytes >> 20, half ? " half-random" : ""); fflush(stdout);
	for (int c = 1; c <= cycles; c++) {
		struct timespec t0, t1; unsigned sum = 0;
		clock_gettime(CLOCK_MONOTONIC, &t0);
		for (int i = 0; i < nbuf; i++) {
			b[i] = malloc(bytes);
			if (!b[i]) { printf("FAIL malloc\n"); return 1; }
			if (half) {
				unsigned long long *q = (unsigned long long *)b[i];
				for (size_t k = 0; k < bytes / 8; k += 8) {
					for (int j = 0; j < 4; j++) {
						x ^= x << 13; x ^= x >> 7; x ^= x << 17;
						q[k + j] = x;
					}
					q[k + 4] = q[k + 5] = q[k + 6] = q[k + 7] = 0;
				}
			} else
				memset(b[i], 0x5a + c, bytes);
			b[i][0] = c + i;
		}
		for (int i = 0; i < nbuf; i++) { sum += (unsigned char)b[i][0]; free(b[i]); }
		clock_gettime(CLOCK_MONOTONIC, &t1);
		printf("cycle %d/%d %.1f s check %u\n", c, cycles,
		       (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9, sum);
		fflush(stdout); fsync(1);
	}
	return 0;
}
