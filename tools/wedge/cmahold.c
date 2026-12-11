// SPDX-License-Identifier: GPL-2.0
/*
 * cmahold: take physical ranges of CMA (reusable reserved memory) away from the page
 * allocator and hold them until rmmod, so that ordinary allocations can no longer land
 * there under memory pressure. alloc_contig_range() migrates out whatever already uses
 * them. The pages are never touched by the CPU here.
 *   insmod cmahold.ko r0=0xff800000,0x800000 r1=0xfd800000,0x2000000
 */
#include <linux/module.h>
#include <linux/gfp.h>
#include <linux/mm.h>
#include <linux/slab.h>

#define NR 4
#define CHUNK 64	/* pages: fallback granularity when a whole range is busy */
static unsigned long ranges[NR][2];
static bool held[NR];
static unsigned long *chunks;	/* pfns of 64-page chunks held by the fallback */
static unsigned long nchunks;
static char *r0, *r1, *r2, *r3;
module_param(r0, charp, 0400);
module_param(r1, charp, 0400);
module_param(r2, charp, 0400);
module_param(r3, charp, 0400);

static int __init cmahold_init(void)
{
	char *spec[NR] = { r0, r1, r2, r3 };
	int i, ok = 0;

	for (i = 0; i < NR; i++) {
		unsigned long base, size, pfn, n;
		int err;

		if (!spec[i])
			continue;
		if (sscanf(spec[i], "%lx,%lx", &base, &size) != 2 || !size ||
		    (base | size) & ~PAGE_MASK) {
			pr_err("cmahold: bad range '%s' (want base,size page aligned)\n", spec[i]);
			continue;
		}
		pfn = PHYS_PFN(base);
		n = size >> PAGE_SHIFT;
		err = alloc_contig_range(pfn, pfn + n, ACR_FLAGS_CMA, GFP_KERNEL);
		if (err) {
			unsigned long c, got = 0;

			if (!chunks)
				chunks = kcalloc(16384, sizeof(*chunks), GFP_KERNEL);
			for (c = pfn; chunks && c + CHUNK <= pfn + n && nchunks < 16384; c += CHUNK)
				if (!alloc_contig_range(c, c + CHUNK, ACR_FLAGS_CMA, GFP_KERNEL)) {
					chunks[nchunks++] = c;
					got++;
				}
			pr_info("cmahold: %#lx+%#lx busy (%d), holding %lu of %lu chunks of %d pages\n",
				base, size, err, got, n / CHUNK, CHUNK);
			ok += !!got;
			continue;
		}
		ranges[i][0] = pfn;
		ranges[i][1] = n;
		held[i] = true;
		ok++;
		pr_info("cmahold: holding %#lx-%#lx (%lu pages)\n", base, base + size - 1, n);
	}
	return ok ? 0 : -ENOMEM;
}

static void __exit cmahold_exit(void)
{
	int i;

	for (i = 0; i < NR; i++)
		if (held[i]) {
			free_contig_range(ranges[i][0], ranges[i][1]);
			pr_info("cmahold: released %#llx\n", (u64)PFN_PHYS(ranges[i][0]));
		}
	for (i = 0; i < nchunks; i++)
		free_contig_range(chunks[i], CHUNK);
	kfree(chunks);
}
module_init(cmahold_init);
module_exit(cmahold_exit);
MODULE_DESCRIPTION("Hold CMA ranges so the page allocator cannot use them");
MODULE_LICENSE("GPL");
