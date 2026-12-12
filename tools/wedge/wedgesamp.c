// SPDX-License-Identifier: GPL-2.0
/*
 * wedgesamp: find out what a core was doing when it wedged (stopped, deaf even to NMIs).
 * Each core samples itself from a CPU-cycles perf counter (delivered as a pseudo-NMI, so
 * it also samples code that runs with interrupts masked) into a per-CPU ring: time, pc,
 * lr, a few frame-pointer return addresses, pstate, pid and comm. A watcher thread checks
 * every 200 ms; when a core has taken no sample for stale_ms and its idle time has not
 * grown either (so it is neither running nor idle), the watcher prints that core's ring.
 * That happens long before the RCU stall panic, while the network log stream still works.
 * With panic_on_silent=1 the watcher panics right after that print, so the trail is the
 * newest text in the pstore/ramoops dmesg record and survives the reset (the RCU stall
 * report would otherwise come 20 s later and push it out of the 32 KB record).
 *   insmod wedgesamp.ko [period=2000000] [stale_ms=2000] [nshow=40] [nbystand=6]
 *                       [panic_on_silent=1]
 *   echo 1 > /sys/module/wedgesamp/parameters/dump_now   prints every core's ring (test)
 */
#include <linux/module.h>
#include <linux/perf_event.h>
#include <linux/kthread.h>
#include <linux/delay.h>
#include <linux/uaccess.h>
#include <linux/sched.h>
#include <linux/tick.h>
#include <linux/timekeeping.h>
#include <linux/cpumask.h>
#include <linux/vmalloc.h>
#include <linux/overflow.h>
#include <linux/slab.h>
#include <linux/atomic.h>

#define RING 256
#define NFR 6

struct samp {
	u64 ts;
	unsigned long pc, lr, fr[NFR];
	u64 pstate;
	pid_t pid;
	char comm[TASK_COMM_LEN];
	u8 idle, user;
};

struct ring {
	struct samp s[RING];
	unsigned long n;
};

static unsigned long period = 1000000;
static unsigned int stale_ms = 2000, nshow = 40, nbystand = 6;
static bool panic_on_silent;
module_param(period, ulong, 0400);
module_param(stale_ms, uint, 0600);
module_param(nshow, uint, 0600);
module_param(nbystand, uint, 0600);
module_param(panic_on_silent, bool, 0600);

static struct ring *ringv;	/* one per possible cpu, vzalloc: too big for module per-cpu space */
#define RING_OF(cpu) (&ringv[cpu])
static struct perf_event *events[NR_CPUS];
static struct task_struct *watchers[2];
static unsigned int watch_cpus[2] = { 0, 6 };
static atomic_t dumped[NR_CPUS];
static int dump_now_set(const char *val, const struct kernel_param *kp);
static const struct kernel_param_ops dump_now_ops = { .set = dump_now_set };
module_param_cb(dump_now, &dump_now_ops, NULL, 0200);

static void sample(struct perf_event *ev, struct perf_sample_data *data, struct pt_regs *regs)
{
	struct ring *r = RING_OF(smp_processor_id());
	struct samp *s = &r->s[r->n % RING];
	unsigned long fp;
	int i;

	s->ts = ktime_get_mono_fast_ns();
	s->pc = instruction_pointer(regs);
	s->lr = regs->regs[30];
	s->pstate = regs->pstate;
	s->user = user_mode(regs);
	s->idle = is_idle_task(current);
	s->pid = current->pid;
	memcpy(s->comm, current->comm, TASK_COMM_LEN);
	fp = s->user ? 0 : regs->regs[29];
	for (i = 0; i < NFR; i++) {
		unsigned long rec[2];

		if (!fp || (fp & 7) || copy_from_kernel_nofault(rec, (void *)fp, sizeof(rec))) {
			s->fr[i] = 0;
			fp = 0;
			continue;
		}
		s->fr[i] = rec[1];
		fp = rec[0];
	}
	smp_wmb();
	r->n++;
}

static void dump_cpu(int cpu, const char *why, unsigned int count)
{
	struct ring *r = RING_OF(cpu);
	unsigned long n = READ_ONCE(r->n), i, from = n > count ? n - count : 0;
	u64 now = ktime_get_mono_fast_ns();

	pr_emerg("wedgesamp: cpu%d %s: %lu samples, last %llu ms ago\n", cpu, why, n,
		n ? (now - r->s[(n - 1) % RING].ts) / 1000000 : 0);
	for (i = from; i < n; i++) {
		struct samp *s = &r->s[i % RING];

		pr_warn("wedgesamp: cpu%d -%llums %s%s %d %s pst=%llx pc=%pS lr=%pS | %pS < %pS < %pS < %pS < %pS < %pS\n",
			cpu, (now - s->ts) / 1000000, s->user ? "U" : "K", s->idle ? "i" : "",
			s->pid, s->comm, s->pstate, (void *)s->pc, (void *)s->lr,
			(void *)s->fr[0], (void *)s->fr[1], (void *)s->fr[2], (void *)s->fr[3],
			(void *)s->fr[4], (void *)s->fr[5]);
	}
}

static int dump_now_set(const char *val, const struct kernel_param *kp)
{
	int cpu;

	for_each_online_cpu(cpu)
		dump_cpu(cpu, "requested", nshow);
	return 0;
}

static int watch(void *unused)
{
	/* each watcher keeps its own view; the dump itself is claimed with atomic_cmpxchg */
	unsigned long *lastn = kcalloc(nr_cpu_ids, sizeof(*lastn), GFP_KERNEL);
	u64 *lastidle = kcalloc(nr_cpu_ids, sizeof(*lastidle), GFP_KERNEL);
	u64 *since = kcalloc(nr_cpu_ids, sizeof(*since), GFP_KERNEL);

	if (!lastn || !lastidle || !since)
		goto out;

	sched_set_fifo(current);
	while (!kthread_should_stop()) {
		u64 now = ktime_get_mono_fast_ns();
		int cpu;

		for_each_online_cpu(cpu) {
			unsigned long n = READ_ONCE(RING_OF(cpu)->n);
			u64 idle = get_cpu_idle_time_us(cpu, NULL);

			if (n != lastn[cpu] || idle != lastidle[cpu]) {
				lastn[cpu] = n;
				lastidle[cpu] = idle;
				since[cpu] = now;
				if (atomic_xchg(&dumped[cpu], 0))
					pr_warn("wedgesamp: cpu%d alive again\n", cpu);
				continue;
			}
			if (cpu != smp_processor_id() && now - since[cpu] > (u64)stale_ms * 1000000 &&
			    !atomic_cmpxchg(&dumped[cpu], 0, 1)) {
				int o;

				for_each_online_cpu(o)
					if (o != cpu)
						dump_cpu(o, "bystander", nbystand);
				/* the silent core last: newest in the log, so the first kept */
				dump_cpu(cpu, "SILENT (no samples, idle time frozen)", nshow);
				if (panic_on_silent)
					panic("wedgesamp: cpu%d silent for %u ms", cpu, stale_ms);
			}
		}
		msleep(200);
	}
out:
	kfree(lastn);
	kfree(lastidle);
	kfree(since);
	while (!kthread_should_stop())
		msleep(200);
	return 0;
}

static void cleanup(void)
{
	int cpu, i;

	for (i = 0; i < 2; i++)
		if (watchers[i])
			kthread_stop(watchers[i]);
	for_each_possible_cpu(cpu)
		if (!IS_ERR_OR_NULL(events[cpu]))
			perf_event_release_kernel(events[cpu]);
	vfree(ringv);
}

static int __init wedgesamp_init(void)
{
	struct perf_event_attr attr = {
		.type = PERF_TYPE_HARDWARE,
		.config = PERF_COUNT_HW_CPU_CYCLES,
		.size = sizeof(attr),
		.pinned = 1,
		.sample_period = period,
	};
	int cpu, i, ok = 0;

	ringv = vzalloc(array_size(nr_cpu_ids, sizeof(*ringv)));
	if (!ringv)
		return -ENOMEM;
	for_each_online_cpu(cpu) {
		events[cpu] = perf_event_create_kernel_counter(&attr, cpu, NULL, sample, NULL);
		if (IS_ERR(events[cpu]))
			pr_err("wedgesamp: cpu%d: perf counter failed %ld\n", cpu, PTR_ERR(events[cpu]));
		else
			ok++;
	}
	if (!ok) {
		cleanup();
		return -ENODEV;
	}
	for (i = 0; i < 2; i++) {
		struct task_struct *t = kthread_create_on_cpu(watch, NULL, watch_cpus[i], "wedgesamp/%u");

		if (IS_ERR(t)) {
			cleanup();
			return PTR_ERR(t);
		}
		watchers[i] = t;
		wake_up_process(t);
	}
	pr_info("wedgesamp: sampling %d cpus every %lu cycles, stale %u ms\n", ok, period, stale_ms);
	return 0;
}

static void __exit wedgesamp_exit(void)
{
	cleanup();
}
module_init(wedgesamp_init);
module_exit(wedgesamp_exit);
MODULE_DESCRIPTION("Per-CPU NMI PC sampler that prints the trail of a core that goes silent");
MODULE_LICENSE("GPL");
