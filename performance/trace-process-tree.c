// macOS active-workload recorder. Each row brackets two independent tree walks.
#include <errno.h>
#include <inttypes.h>
#include <libproc.h>
#include <limits.h>
#include <mach/mach_time.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

enum { capacity = 128 };
struct member {
    pid_t pid, parent;
    struct rusage_info_v4 usage;
};
struct tree {
    struct member members[capacity];
    int count;
};

static int by_pid(const void *a, const void *b) {
    const struct member *left = a, *right = b;
    return (left->pid > right->pid) - (left->pid < right->pid);
}

static const char *walk(struct tree *tree, pid_t root, uint64_t start) {
    tree->members[0] = (struct member){.pid = root};
    tree->count = 1;
    for (int i = 0; i < tree->count; i++) {
        struct member *m = &tree->members[i];
        if (proc_pid_rusage(m->pid, RUSAGE_INFO_V4, (rusage_info_t *)&m->usage) != 0)
            return i == 0 ? "root-unreadable" : "member-unreadable";
        if (m->usage.ri_proc_exit_abstime || !m->usage.ri_proc_start_abstime)
            return i == 0 ? "root-exited" : "member-exited";
        if (i == 0 && start != m->usage.ri_proc_start_abstime) return "root-replaced";
        pid_t children[capacity];
        errno = 0;
        int n = proc_listchildpids(m->pid, children, sizeof(children));
        if (n < 0 || (n == 0 && errno)) return "children-unreadable";
        if (n > capacity - tree->count) return "member-limit";
        for (int j = 0; j < n; j++) {
            if (children[j] <= 0) return "invalid-child";
            for (int k = 0; k < tree->count; k++)
                if (tree->members[k].pid == children[j]) return "membership-changed";
            tree->members[tree->count++] = (struct member){.pid = children[j], .parent = m->pid};
        }
    }
    qsort(tree->members, tree->count, sizeof(tree->members[0]), by_pid);
    return NULL;
}

static const char *sample(pid_t pid, uint64_t start, struct tree *first, struct tree *second) {
    const char *error = walk(first, pid, start);
    if (error) return error;
    error = walk(second, pid, start);
    if (error) return error;
    if (first->count != second->count) return "membership-changed";
    for (int i = 0; i < first->count; i++) {
        struct member *a = &first->members[i], *b = &second->members[i];
        if (a->pid != b->pid || a->parent != b->parent ||
            a->usage.ri_proc_start_abstime != b->usage.ri_proc_start_abstime)
            return "membership-changed";
    }
    return NULL;
}

static long number(const char *s, long min, long max) {
    char *end;
    errno = 0;
    long n = strtol(s, &end, 10);
    return errno || *end || end == s || n < min || n > max ? -1 : n;
}

static void members_json(const struct tree *tree) {
    fputs(",\"members\":[", stdout);
    uint64_t sum = 0;
    for (int i = 0; i < tree->count; i++) {
        const struct member *m = &tree->members[i];
        const struct rusage_info_v4 *u = &m->usage;
        sum += u->ri_phys_footprint;
        printf("%s{\"pid\":%d,\"parent\":%d,\"startTicks\":%" PRIu64
               ",\"cpuTicks\":%" PRIu64 ",\"reapedChildCpuTicks\":%" PRIu64
               ",\"footprintBytes\":%" PRIu64 ",\"lifetimePeakBytes\":%" PRIu64 "}",
               i ? "," : "", m->pid, m->parent, u->ri_proc_start_abstime,
               u->ri_user_time + u->ri_system_time, u->ri_child_user_time + u->ri_child_system_time,
               u->ri_phys_footprint, u->ri_lifetime_max_phys_footprint);
    }
    printf("],\"observedTreeBytes\":%" PRIu64, sum);
}

int main(int argc, char **argv) {
    if (argc != 4) {
        fputs("usage: trace-process-tree ROOT_PID INTERVAL_MS(1..1000) DURATION_MS(1..300000)\n", stderr);
        return 2;
    }
    long pid = number(argv[1], 1, INT_MAX), ms = number(argv[2], 1, 1000);
    long duration = number(argv[3], 1, 300000);
    if (pid < 0 || ms < 0 || duration < 0 || pid == getpid()) return 2;
    struct rusage_info_v4 root;
    if (proc_pid_rusage((pid_t)pid, RUSAGE_INFO_V4, (rusage_info_t *)&root) || root.ri_proc_exit_abstime) {
        fputs("target root unavailable\n", stderr);
        return 1;
    }
    mach_timebase_info_data_t base;
    if (mach_timebase_info(&base) != KERN_SUCCESS || !base.numer || !base.denom) return 1;
    uint64_t ticks_per_ms = 1000000ULL * base.denom;
    uint64_t step = ms * ticks_per_ms / base.numer;
    if (!step) return 1;
    setvbuf(stdout, NULL, _IOLBF, 0);
    printf("{\"type\":\"header\",\"version\":1,\"rootPid\":%ld,\"rootStartTicks\":%" PRIu64
           ",\"numer\":%u,\"denom\":%u,\"intervalMs\":%ld,\"durationMs\":%ld}\n",
           pid, root.ri_proc_start_abstime, base.numer, base.denom, ms, duration);
    const uint64_t begin = mach_absolute_time(), end = begin + duration * ticks_per_ms / base.numer;
    uint64_t next = begin, valid = 0, invalid = 0, skipped = 0;
    const uint64_t cpu_begin = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
    struct tree first, second;
    bool lost = false;
    while (next < end) {
        while (mach_absolute_time() < next) mach_wait_until(next);
        uint64_t from = mach_absolute_time();
        if (from >= end) break;
        const char *error = sample((pid_t)pid, root.ri_proc_start_abstime, &first, &second);
        uint64_t to = mach_absolute_time();
        printf("{\"type\":\"sample\",\"fromTicks\":%" PRIu64 ",\"toTicks\":%" PRIu64, from, to);
        if (error) {
            printf(",\"error\":\"%s\"", error);
            invalid++;
            lost = strncmp(error, "root-", 5) == 0;
        } else {
            members_json(&second);
            valid++;
        }
        puts("}");
        if (ferror(stdout)) return 1;
        if (lost) break;
        next += step;
        uint64_t now = mach_absolute_time();
        while (next < now && next < end) { next += step; skipped++; }
    }
    uint64_t finished = mach_absolute_time();
    printf("{\"type\":\"end\",\"fromTicks\":%" PRIu64 ",\"toTicks\":%" PRIu64
           ",\"valid\":%" PRIu64 ",\"invalid\":%" PRIu64 ",\"skippedSlots\":%" PRIu64
           ",\"rootLost\":%s,\"recorderCpuNs\":%" PRIu64 "}\n", begin, finished,
           valid, invalid, skipped, lost ? "true" : "false",
           clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu_begin);
    return !valid || lost || fflush(stdout) || ferror(stdout);
}
