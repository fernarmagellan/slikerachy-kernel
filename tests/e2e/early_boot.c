#define _GNU_SOURCE
#include <fcntl.h>
#include <linux/reboot.h>
#include <stdio.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <unistd.h>

int main(void)
{
    if (getpid() != 1 || mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) != 0)
        return 1;
    int serial = open("/dev/ttyS0", O_WRONLY | O_NOCTTY);
    if (serial < 0)
        return 2;
    if (mount("proc", "/proc", "proc", MS_NOSUID | MS_NODEV | MS_NOEXEC, NULL) != 0) {
        dprintf(serial, "MYOS_EARLY_BOOT_FAIL: proc mount\n");
        return 3;
    }
    int proc = open("/proc/1/status", O_RDONLY);
    if (proc < 0) {
        dprintf(serial, "MYOS_EARLY_BOOT_FAIL: proc PID 1 unreadable\n");
        return 4;
    }
    close(proc);
    dprintf(serial, "MYOS_EARLY_BOOT_PASS: pid=1 proc=ok serial=ok\n");
    close(serial);
    reboot(LINUX_REBOOT_CMD_POWER_OFF); /* This binary only runs as VM PID 1. */
    return 5;
}
