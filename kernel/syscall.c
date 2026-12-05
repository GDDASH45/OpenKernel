#include <stdint.h>
#include <kernel/syscall.h>
#include <kernel/process.h>
#include <driver/keyboard.h>
#include <driver/net.h>
#include <kvideo/fb.h>
#include "../fs/vfs.h"
#include <write/write.h>
#include <kernel.h>
#include <kernel/module.h>
#include <kernel/vdso.h>
#include <kernel/pit.h>
#include <kernel/acpi.h>
#include <kernel/user.h>
#include <memory/vmm.h>
#include <fs/okfs/okfs.h>

#define OK_SYSCALL_WRITE_MAX   4096u
#define OK_SYSCALL_READDIR_MAX 1024u
#define OK_SYSCALL_DEVICE_IO_MAX 4096u

extern int execve(const char *filename, char *const argv[],
                  char *const envp[]);

#define OK_MODULE_ARGUMENT_MAX 256u

static int32_t copy_user_string(uint32_t address, char *destination,
                                uint32_t capacity)
{
    struct process *process = process_current();

    if (address == 0 || destination == 0 || capacity == 0 ||
        process == 0 || process->address_space == 0) {
        return -OK_EFAULT;
    }

    for (uint32_t index = 0; index < capacity; index++) {
        if (address > UINT32_MAX - index ||
            vmm_copy_from_user(process->address_space, &destination[index],
                               address + index, 1) != 0) {
            return -OK_EFAULT;
        }
        if (destination[index] == '\0') {
            return 0;
        }
    }
    destination[capacity - 1u] = '\0';
    return -OK_ENAMETOOLONG;
}

static int module_syscall_allowed(void)
{
    struct process *process = process_current();

    return process != 0 &&
           (process->uid == UID_SROOT || process->uid == UID_ROOT);
}

static int32_t console_write(const char *buffer, uint32_t size) {
    int result;

    if (buffer == 0 && size != 0) {
        return -OK_EFAULT;
    }

    if (size > OK_SYSCALL_WRITE_MAX) {
        size = OK_SYSCALL_WRITE_MAX;
    }

    if (size == 0) {
        return 0;
    }

    result = vfs_console_write(buffer, size);

    return result < 0 ? -OK_EIO : result;
}

int32_t syscall_dispatch(uint32_t number,
                         uint32_t arg1,
                         uint32_t arg2,
                         uint32_t arg3) {
    switch (number) {
    case OK_SYS_EXIT:
        process_exit_current((int32_t)arg1);
        return 0;

    case OK_SYS_WRITE: {
        const char *buffer = (const char *)(uintptr_t)arg2;

        if (arg1 != OK_STDOUT_FILENO &&
            arg1 != OK_STDERR_FILENO) {
            return -OK_EBADF;
        }

        return console_write(buffer, arg3);
    }

    case OK_SYS_CONSOLE_WRITE:
        return console_write(
            (const char *)(uintptr_t)arg1,
            arg2
        );

    case OK_SYS_GETPID:
        return (int32_t)process_current_pid();

    case OK_SYS_GETUID: {
        struct process *process = process_current();
        return process != 0 ? (int32_t)process->uid : -OK_EPERM;
    }

    case OK_SYS_GETPPID: {
        struct process *process = process_current();
        return process != 0 ? (int32_t)process->parent_pid : -OK_EPERM;
    }

    case OK_SYS_UPTIME_MS:
        return (int32_t)(uint32_t)pit_get_uptime_ms();

    case OK_SYS_GETTICKS:
        return (int32_t)(uint32_t)pit_get_ticks();

    case OK_SYS_VDSO:
        return (int32_t)(uintptr_t)vdso_page();

    case OK_SYS_LOAD_OSO:
        if (arg1 == 0) {
            return -OK_EFAULT;
        }
        return process_load_oso((const char *)(uintptr_t)arg1);

    case OK_SYS_YIELD:
        __asm__ volatile ("pause" ::: "memory");
        return 0;

    case OK_SYS_FORK:
        return process_fork_current();

    case OK_SYS_EXECVE:
        return execve(
            (const char *)(uintptr_t)arg1,
            (char *const *)(uintptr_t)arg2,
            (char *const *)(uintptr_t)arg3
        );

    case OK_SYS_GETCHAR: {
        char character;

        if (!keyboard_try_get_char(&character)) {
            return -OK_EAGAIN;
        }

        return (uint8_t)character;
    }

    case OK_SYS_CLEAR:
        k_clear_screen();
        return 0;

    case OK_SYS_FB_WRITE:
        if (arg2 == 0 && arg3 != 0) {
            return -OK_EFAULT;
        }
        if (arg3 > 1024u * 1024u) {
            return -22;
        }
        return fb_write_at(arg1, (const void *)(uintptr_t)arg2, arg3) < 0
                   ? -OK_EIO
                   : (int32_t)arg3;

    case OK_SYS_FB_PUT_PIXEL:
        return fb_put_rgb_pixel(arg1, arg2, arg3) == 0 ? 0 : -OK_EIO;

    case OK_SYS_FB_CLEAR:
        if (!fb_is_ready()) {
            return -OK_EIO;
        }
        fb_clear(arg1);
        return 0;

    case OK_SYS_FB_GET_INFO: {
        struct ok_fb_info *info = (struct ok_fb_info *)(uintptr_t)arg1;

        if (info == 0) {
            return -OK_EFAULT;
        }
        if (!fb_is_ready()) {
            return -OK_EIO;
        }
        info->width = fb_width();
        info->height = fb_height();
        info->pitch = fb_pitch();
        info->bits_per_pixel = fb_bits_per_pixel();
        return 0;
    }

    case OK_SYS_OPEN: {
        struct process *process = process_current();
        struct okfs_stat stat;
        char path[OK_OPEN_PATH_MAX];
        uint32_t access = arg2 & 3u;
        uint32_t flags = arg2;
        int32_t copied;
        uint32_t slot;

        if (process == 0) {
            return -OK_EIO;
        }
        if ((flags & ~(OK_O_CREAT | 3u)) != 0 ||
            access > OK_O_RDWR) {
            return -OK_EINVAL;
        }
        copied = copy_user_string(arg1, path, sizeof(path));
        if (copied != 0) {
            return copied;
        }
        if (okfs_stat(path, &stat) != 0) {
            if (!(flags & OK_O_CREAT)) {
                return -OK_ENOENT;
            }
            if (okfs_create(path, arg3) != 0 ||
                okfs_stat(path, &stat) != 0) {
                return -OK_EIO;
            }
        }
        if (stat.type != OKFS_TYPE_FILE) {
            return -OK_EISDIR;
        }

        for (slot = 0; slot < OK_OPEN_MAX; slot++) {
            if (!process->files[slot].used) {
                break;
            }
        }
        if (slot == OK_OPEN_MAX) {
            return -OK_EMFILE;
        }

        process->files[slot].used = 1;
        process->files[slot].flags = flags;
        for (uint32_t index = 0; index < sizeof(path); index++) {
            process->files[slot].path[index] = path[index];
            if (path[index] == '\0') {
                break;
            }
        }
        return (int32_t)(slot + 3u);
    }

    case OK_SYS_MKDIR: {
        char path[OK_MODULE_ARGUMENT_MAX];
        int32_t copied = copy_user_string(arg1, path, sizeof(path));

        if (copied != 0) {
            return copied;
        }
        if (okfs_mkdir(path, arg2) == 0) {
            return 0;
        }
        return -OK_EIO;
    }

    case OK_SYS_MKDEV:
        if (arg1 == 0) {
            return -OK_EFAULT;
        }

        return vfs_create_device(
                   (const char *)(uintptr_t)arg1,
                   arg2
               ) == 0
                   ? 0
                   : -22;

    case OK_SYS_READDIR:
        if (arg1 == 0 || arg2 == 0 || arg3 == 0) {
            return -OK_EFAULT;
        }

        if (arg3 > OK_SYSCALL_READDIR_MAX) {
            return -22;
        }

        return vfs_list_directory(
            (const char *)(uintptr_t)arg1,
            (char *)(uintptr_t)arg2,
            arg3
        );

    case OK_SYS_DEVICE_READ:
        if (arg1 == 0 || (arg2 == 0 && arg3 != 0)) {
            return -OK_EFAULT;
        }
        if (arg3 > OK_SYSCALL_DEVICE_IO_MAX) {
            return -22;
        }
        {
            int result = vfs_read_file(
                vfs_get_root(),
                (const char *)(uintptr_t)arg1,
                (char *)(uintptr_t)arg2,
                arg3
            );
            return result == -11 ? -OK_EAGAIN :
                   result == -28 ? -28 :
                   result < 0 ? -OK_EIO : result;
        }

    case OK_SYS_DEVICE_WRITE:
        if (arg1 == 0 || (arg2 == 0 && arg3 != 0)) {
            return -OK_EFAULT;
        }
        if (arg3 > OK_SYSCALL_DEVICE_IO_MAX) {
            return -22;
        }
        {
            int result = vfs_write_file(
                vfs_get_root(),
                (const char *)(uintptr_t)arg1,
                (const char *)(uintptr_t)arg2,
                arg3
            );
            return result == -11 ? -OK_EAGAIN :
                   result == -28 ? -28 :
                   result < 0 ? -OK_EIO : result;
        }

    case OK_SYS_NET_UDP_SEND: {
        const struct net_udp_send_request *request =
            (const struct net_udp_send_request *)(uintptr_t)arg1;

        if (request == 0 || (request->data == 0 && request->length != 0)) {
            return -OK_EFAULT;
        }
        if (request->length > NET_UDP_PAYLOAD_MAX) {
            return -22;
        }
        int result = net_udp_send(request->destination_ipv4,
                                 request->source_port,
                                 request->destination_port,
                                 request->data, request->length);
        return result == -11 ? -OK_EAGAIN :
               result < 0 ? -OK_EIO : result;
    }

    case OK_SYS_NET_UDP_RECEIVE: {
        struct net_udp_packet *packet =
            (struct net_udp_packet *)(uintptr_t)arg2;
        int result;

        if (packet == 0) {
            return -OK_EFAULT;
        }
        result = net_udp_receive((uint16_t)arg1, packet);
        return result == -11 ? -OK_EAGAIN :
               result < 0 ? -OK_EIO : result;
    }

    case OK_SYS_NET_GET_IPV4:
        return (int32_t)net_ipv4_address();

    case OK_SYS_MODULE_INSERT: {
        char path[OK_MODULE_ARGUMENT_MAX];
        int32_t copied;

        if (!module_syscall_allowed()) {
            return -OK_EPERM;
        }
        copied = copy_user_string(arg1, path, sizeof(path));
        if (copied != 0) {
            return copied;
        }
        return module_load_from_initrd(path) == 0 ? 0 : -22;
    }

    case OK_SYS_MODULE_REMOVE: {
        char name[OK_MODULE_ARGUMENT_MAX];
        int32_t copied;

        if (!module_syscall_allowed()) {
            return -OK_EPERM;
        }
        copied = copy_user_string(arg1, name, sizeof(name));
        if (copied != 0) {
            return copied;
        }
        return module_remove(name) == 0 ? 0 : -22;
    }

    case OK_SYS_REBOOT:
        acpi_reboot();
        return 0;

    case OK_SYS_FILE_READ: {
        int result;

        if (arg1 == 0 || arg2 == 0) {
            return -OK_EFAULT;
        }
        result = okfs_read((const char *)(uintptr_t)arg1,
                           (void *)(uintptr_t)arg2, arg3);
        return result == -2 ? -22 :
               result < 0 ? -OK_EIO : result;
    }

    case OK_SYS_FILE_READ_AT: {
        char path[OK_OPEN_PATH_MAX];
        int32_t copied;
        int result;

        if (arg1 == 0 || arg2 == 0) {
            return -OK_EFAULT;
        }
        copied = copy_user_string(arg1, path, sizeof(path));
        if (copied != 0) {
            return copied;
        }
        result = vfs_read_file_at(
            vfs_get_root(), path,
            (char *)(uintptr_t)arg2,
            OK_SYSCALL_DEVICE_IO_MAX, arg3);
        return result == -11 ? -OK_EAGAIN :
               result < 0 ? -OK_EIO : result;
    }

    case OK_SYS_PANIC:
        panic("OpenKernel: panicc syscall invoked");
        break;

    default:
        (void)arg1;
        (void)arg2;
        (void)arg3;

        return -OK_ENOSYS;
    }
}