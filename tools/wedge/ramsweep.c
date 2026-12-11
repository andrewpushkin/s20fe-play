// SPDX-License-Identifier: GPL-2.0
/*
 * ramsweep: read one word from every page of RAM that the kernel maps, from start to end,
 * to find memory that the secure world protects while Linux considers it usable. Such a
 * read never completes: the core stops, ignores NMIs and the RCU stall panics the kernel.
 * Pages that are not mapped (nomap regions, the kernel image alias, KFENCE guards) are
 * skipped via pfn_is_map_memory() and get_kernel_nofault(), so they cannot oops.
 * The position is logged every logmb MB (and every page with logmb=0), so the last line
 * before a freeze brackets the bad region.
 *   insmod ramsweep.ko start=0x80000000 end=0x280000000 [logmb=1] [delay_ms=1]
 */
#include <linux/module.h>
#include <linux/mm.h>
#include <linux/io.h>
#include <linux/delay.h>
#include <linux/uaccess.h>
#include <linux/sched.h>

static unsigned long start = 0x80000000UL, end = 0x280000000UL;
static unsigned int logmb = 1, delay_ms = 1;
module_param(start, ulong, 0400);
module_param(end, ulong, 0400);
module_param(logmb, uint, 0400);
module_param(delay_ms, uint, 0400);

static int __init ramsweep_init(void)
{
	unsigned long p, read = 0, skipped = 0, faulted = 0;
	unsigned long logmask = logmb ? ((unsigned long)logmb << 20) - 1 : 0;

	pr_info("ramsweep: cpu%d %#lx-%#lx\n", raw_smp_processor_id(), start, end);
	for (p = start & PAGE_MASK; p < end; p += PAGE_SIZE) {
		unsigned long pfn = PHYS_PFN(p);
		u64 v;

		if ((p & logmask) == 0) {
			pr_info("ramsweep: at %#lx (read %lu skipped %lu faulted %lu)\n",
				p, read, skipped, faulted);
			if (delay_ms)
				mdelay(delay_ms);
			cond_resched();
		}
		if (!pfn_valid(pfn) || !pfn_is_map_memory(pfn)) {
			skipped++;
			continue;
		}
		if (get_kernel_nofault(v, (u64 *)phys_to_virt(p))) {
			faulted++;
			continue;
		}
		read++;
	}
	pr_info("ramsweep: done %#lx-%#lx, read %lu pages, skipped %lu, faulted %lu\n",
		start, end, read, skipped, faulted);
	return -EAGAIN;
}
module_init(ramsweep_init);
MODULE_DESCRIPTION("Read every mapped RAM page to find secure-protected memory");
MODULE_LICENSE("GPL");
