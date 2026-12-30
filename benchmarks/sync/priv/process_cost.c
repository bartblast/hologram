// Reads what processes have cost so far, for HologramSyncBenchmark.ProcessCost. macOS only.
//
// Each line on stdin holds process ids separated by spaces. For each id, in the same order, it
// answers with a line on stdout: "<pid> <cpu ns> <runnable ns> <instructions>", or "<pid>
// error <reason>" for a process it can't read. Runnable time is the time its threads were running
// or waiting for a core. Ends when stdin closes.

#include <errno.h>
#include <inttypes.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>

static mach_timebase_info_data_t timebase;

// The times are in Mach ticks, which are nanoseconds on Intel only.
static uint64_t to_ns(uint64_t ticks) {
  return (uint64_t)((__uint128_t)ticks * timebase.numer / timebase.denom);
}

static void answer(int pid) {
  struct rusage_info_v4 usage;

  if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage) != 0) {
    printf("%d error %s\n", pid, strerror(errno));
    return;
  }

  printf("%d %" PRIu64 " %" PRIu64 " %" PRIu64 "\n", pid,
         to_ns(usage.ri_user_time + usage.ri_system_time), to_ns(usage.ri_runnable_time),
         usage.ri_instructions);
}

int main(void) {
  char *line = NULL;
  size_t capacity = 0;

  if (mach_timebase_info(&timebase) != KERN_SUCCESS) return 1;

  while (getline(&line, &capacity, stdin) != -1) {
    char *rest = line;
    char *token;

    while ((token = strsep(&rest, " \n")) != NULL) {
      if (*token != '\0') answer(atoi(token));
    }

    fflush(stdout);
  }

  return 0;
}
