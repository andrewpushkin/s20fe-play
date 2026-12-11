// SPDX-License-Identifier: GPL-2.0
/*
 * dmasweep: make the UFS controller DMA into every physical RAM block, in address order,
 * to find memory that a bus master other than the CPU may not write (ramsweep only proves
 * the CPU can read it). For each 2 MB block from start to end: take the block away from the
 * page allocator with alloc_contig_range() (which migrates its current users out), log
 * its address, read 2 MB of a block device into it with plain bios, and give it back.
 * Blocks that cannot be taken (unmovable kernel memory, holes, nomap) are skipped and
 * counted. Reads only: the disk is never written.
 *   insmod dmasweep.ko dev=/dev/sda start=0x80000000 end=0x280000000 [delay_ms=5]
 */
#include <linux/module.h>
#include <linux/blkdev.h>
#include <linux/bio.h>
#include <linux/gfp.h>
#include <linux/mm.h>
#include <linux/delay.h>
#include <linux/fs.h>
#include <linux/sched.h>

#define BLOCK_PAGES 512	/* 2 MB */

static char *dev = "/dev/sda";
static unsigned long start = 0x80000000UL, end = 0x280000000UL;
static unsigned int delay_ms = 5;
module_param(dev, charp, 0400);
module_param(start, ulong, 0400);
module_param(end, ulong, 0400);
module_param(delay_ms, uint, 0400);

static int read_into(struct block_device *bdev, unsigned long pfn, unsigned long nr)
{
	unsigned long done = 0;
	int err = 0;

	while (done < nr && !err) {
		unsigned long n = min_t(unsigned long, nr - done, BIO_MAX_VECS), i;
		struct bio *bio = bio_alloc(bdev, n, REQ_OP_READ, GFP_KERNEL);

		bio->bi_iter.bi_sector = (done << PAGE_SHIFT) >> SECTOR_SHIFT;
		for (i = 0; i < n; i++)
			__bio_add_page(bio, pfn_to_page(pfn + done + i), PAGE_SIZE, 0);
		err = submit_bio_wait(bio);
		bio_put(bio);
		done += n;
	}
	return err;
}

static int __init dmasweep_init(void)
{
	struct file *f = bdev_file_open_by_path(dev, BLK_OPEN_READ, NULL, NULL);
	struct block_device *bdev;
	unsigned long p, swept = 0, skipped = 0, failed = 0;

	if (IS_ERR(f)) {
		pr_err("dmasweep: cannot open %s: %ld\n", dev, PTR_ERR(f));
		return PTR_ERR(f);
	}
	bdev = file_bdev(f);
	pr_info("dmasweep: %s, %#lx-%#lx\n", dev, start, end);
	for (p = ALIGN(start, BLOCK_PAGES << PAGE_SHIFT); p < end; p += BLOCK_PAGES << PAGE_SHIFT) {
		unsigned long pfn = PHYS_PFN(p);
		int err;

		if (!pfn_valid(pfn) || !pfn_valid(pfn + BLOCK_PAGES - 1) ||
		    alloc_contig_range(pfn, pfn + BLOCK_PAGES, ACR_FLAGS_NONE,
				       GFP_KERNEL | __GFP_NOWARN)) {
			skipped++;
			continue;
		}
		pr_info("dmasweep: dma into %#lx\n", p);
		if (delay_ms)
			msleep(delay_ms);
		err = read_into(bdev, pfn, BLOCK_PAGES);
		free_contig_range(pfn, BLOCK_PAGES);
		if (err) {
			failed++;
			pr_err("dmasweep: read into %#lx failed %d\n", p, err);
		}
		swept++;
		cond_resched();
		if (fatal_signal_pending(current))
			break;
	}
	fput(f);
	pr_info("dmasweep: done %#lx-%#lx: %lu blocks swept, %lu skipped, %lu failed\n",
		start, end, swept, skipped, failed);
	return -EAGAIN;
}
module_init(dmasweep_init);
MODULE_DESCRIPTION("Sweep UFS DMA reads across physical RAM to find blocks a device may not write");
MODULE_LICENSE("GPL");
