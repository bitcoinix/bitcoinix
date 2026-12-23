#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pwd.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

struct parsed_args {
    const char *target_dir;
    const char *target_net;
    const char *refused_opt;
    bool allow_fallback;
};

static size_t clean_dir_len(const char *path) {
    size_t len = strlen(path);
    while (len > 1 && path[len - 1] == '/') {
        len--;
    }
    return len;
}

static bool match_opt_value(int argc, char **argv, int *idx, const char *opt, const char **val) {
    size_t len = strlen(opt);
    const char *arg = argv[*idx];
    if (strcmp(arg, opt) == 0) {
        *val = (*idx + 1 < argc) ? argv[++(*idx)] : NULL;
        return true;
    }
    if (strncmp(arg, opt, len) == 0 && arg[len] == '=') {
        *val = arg + len + 1;
        return true;
    }
    return false;
}

static void parse_long_opt(int argc, char **argv, int *idx, struct parsed_args *out) {
    const char *arg = argv[*idx];
    const char *val = NULL;

    if (strcmp(arg, "--help") == 0 || strcmp(arg, "--version") == 0) {
        out->allow_fallback = true;
    } else if (match_opt_value(argc, argv, idx, "--conf", &val)) {
        if (!out->refused_opt) {
            out->refused_opt = "--conf";
        }
    } else if (match_opt_value(argc, argv, idx, "--rpc-file", &val)) {
        if (!out->refused_opt) {
            out->refused_opt = "--rpc-file";
        }
    } else if (match_opt_value(argc, argv, idx, "--lightning-dir", &val)) {
        if (val) {
            out->target_dir = val;
        }
    } else if (match_opt_value(argc, argv, idx, "--network", &val)) {
        if (val) {
            out->target_net = val;
        }
    } else if (strcmp(arg, "--mainnet") == 0) {
        out->target_net = "bitcoin";
    } else if (strcmp(arg, "--regtest") == 0 || strcmp(arg, "--signet") == 0 ||
               strcmp(arg, "--testnet") == 0 || strcmp(arg, "--testnet4") == 0) {
        out->target_net = arg + 2;
    } else {
        /* Skip separate argument values of other long options so they are not
         * mistaken for flags or the RPC method name. */
        (void)(match_opt_value(argc, argv, idx, "--notifications", &val) ||
               match_opt_value(argc, argv, idx, "--filter", &val) ||
               match_opt_value(argc, argv, idx, "--commando", &val));
    }
}

static void parse_short_opt(int argc, char **argv, int *idx, struct parsed_args *out) {
    for (const char *p = argv[*idx] + 1; *p != '\0'; p++) {
        if (*p == 'h' || *p == 'V') {
            out->allow_fallback = true;
        }
        if (*p == 'N' || *p == 'l' || *p == 'c') {
            if (p[1] == '\0' && *idx + 1 < argc) {
                (*idx)++;
            }
            break;
        }
    }
}

/*
 * Scan user arguments for the socket location (--lightning-dir and network
 * flags), disallowed --conf / --rpc-file flags, and whether a failed
 * verification may fall back to --rpc-file=/dev/null (--help/-h, --version/-V,
 * or `help <cmd>`).
 */
static void parse_user_args(int argc, char **argv, struct parsed_args *out) {
    const char *method = NULL;
    bool has_method_arg = false;
    bool after_dd = false;

    for (int i = 0; i < argc; i++) {
        const char *arg = argv[i];
        if (!after_dd && strcmp(arg, "--") == 0) {
            after_dd = true;
            continue;
        }
        if (after_dd || arg[0] != '-' || arg[1] == '\0') {
            if (!method) {
                method = arg;
            } else {
                has_method_arg = true;
            }
            continue;
        }
        if (arg[1] == '-') {
            parse_long_opt(argc, argv, &i, out);
        } else {
            parse_short_opt(argc, argv, &i, out);
        }
    }

    if (method && strcmp(method, "help") == 0 && has_method_arg) {
        out->allow_fallback = true;
    }
}

static bool lookup_uid(const char *user, uid_t *uid, bool quiet) {
    errno = 0;
    struct passwd *pw = getpwnam(user);
    if (!pw) {
        if (!quiet) {
            if (errno != 0) {
                fprintf(stderr, "lightning-cli: cannot look up user '%s': %s\n", user, strerror(errno));
            } else {
                fprintf(stderr, "lightning-cli: user '%s' not found\n", user);
            }
        }
        return false;
    }
    *uid = pw->pw_uid;
    return true;
}

static int open_checked_dir(
    int dirfd,
    const char *name,
    const char *path,
    int flags,
    uid_t cln_uid,
    const char *user,
    bool quiet
) {
    int fd = openat(dirfd, name, flags);
    if (fd < 0) {
        if (!quiet) {
            if ((flags & O_NOFOLLOW) && errno == ELOOP) {
                fprintf(stderr, "lightning-cli: '%s' must not be a symlink\n", path);
            } else {
                fprintf(stderr, "lightning-cli: cannot open '%s': %s\n", path, strerror(errno));
            }
        }
        return -1;
    }

    struct stat st;
    if (fstat(fd, &st) != 0) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: cannot stat '%s': %s\n", path, strerror(errno));
        }
        close(fd);
        return -1;
    }
    if (!S_ISDIR(st.st_mode)) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: '%s' is not a directory\n", path);
        }
        close(fd);
        return -1;
    }
    if (st.st_uid != cln_uid && st.st_uid != 0) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: '%s' is not owned by user '%s' or root\n", path, user);
        }
        close(fd);
        return -1;
    }
    return fd;
}

static int open_checked_socket(
    int net_fd,
    const char *rpc_path,
    uid_t cln_uid,
    const char *user,
    bool quiet
) {
    int sock_fd = openat(net_fd, "lightning-rpc", O_PATH | O_NOFOLLOW | O_CLOEXEC);
    if (sock_fd < 0) {
        if (!quiet) {
            if (errno == ELOOP) {
                fprintf(stderr, "lightning-cli: '%s' must not be a symlink\n", rpc_path);
            } else {
                fprintf(stderr, "lightning-cli: cannot open '%s': %s\n", rpc_path, strerror(errno));
            }
        }
        return -1;
    }

    struct stat st;
    if (fstat(sock_fd, &st) != 0) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: cannot stat '%s': %s\n", rpc_path, strerror(errno));
        }
        close(sock_fd);
        return -1;
    }
    if (S_ISLNK(st.st_mode)) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: '%s' must not be a symlink\n", rpc_path);
        }
        close(sock_fd);
        return -1;
    }
    if (!S_ISSOCK(st.st_mode)) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: '%s' is not a socket\n", rpc_path);
        }
        close(sock_fd);
        return -1;
    }
    if (st.st_uid != cln_uid) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: '%s' is not owned by user '%s'\n", rpc_path, user);
        }
        close(sock_fd);
        return -1;
    }

    int keep_fd = fcntl(sock_fd, F_DUPFD, 3);
    int dup_err = errno;
    close(sock_fd);
    if (keep_fd < 0 && !quiet) {
        fprintf(stderr, "lightning-cli: cannot duplicate fd for '%s': %s\n", rpc_path, strerror(dup_err));
    }
    return keep_fd;
}

static int open_verified_socket(
    const char *user,
    const char *raw_data_dir,
    const char *network,
    bool quiet
) {
    if (raw_data_dir[0] == '\0') {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: data directory path is empty\n");
        }
        return -1;
    }
    if (network[0] == '\0' || strchr(network, '/') != NULL ||
        strcmp(network, ".") == 0 || strcmp(network, "..") == 0) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: invalid network name '%s'\n", network);
        }
        return -1;
    }

    uid_t cln_uid = 0;
    if (!lookup_uid(user, &cln_uid, quiet)) {
        return -1;
    }

    char *data_dir = strndup(raw_data_dir, clean_dir_len(raw_data_dir));
    char *net_path = NULL;
    char *rpc_path = NULL;
    const char *sep = (data_dir && strcmp(data_dir, "/") == 0) ? "" : "/";
    if (!data_dir ||
        asprintf(&net_path, "%s%s%s", data_dir, sep, network) < 0 ||
        asprintf(&rpc_path, "%s/lightning-rpc", net_path) < 0) {
        if (!quiet) {
            fprintf(stderr, "lightning-cli: out of memory\n");
        }
        free(net_path);
        free(rpc_path);
        free(data_dir);
        return -1;
    }

    int keep_fd = -1;
    /* Follow symlinks on dataDir itself (root configures it); enforce O_NOFOLLOW
     * on the clightning-writable entries inside it. */
    int data_fd = open_checked_dir(
        AT_FDCWD, data_dir, data_dir, O_PATH | O_DIRECTORY | O_CLOEXEC, cln_uid, user, quiet
    );
    if (data_fd >= 0) {
        int net_fd = open_checked_dir(
            data_fd, network, net_path, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, cln_uid, user, quiet
        );
        close(data_fd);
        if (net_fd >= 0) {
            keep_fd = open_checked_socket(net_fd, rpc_path, cln_uid, user, quiet);
            close(net_fd);
        }
    }

    free(net_path);
    free(rpc_path);
    free(data_dir);
    return keep_fd;
}

static int exec_lightning_cli(
    const char *cln_bin,
    const char *cli_conf,
    const char *default_data_dir,
    const char *default_network,
    const char *rpc_arg,
    int user_argc,
    char **user_argv
) {
    char *conf_arg = NULL;
    char *dir_arg = NULL;
    char *net_arg = NULL;
    char **new_argv = calloc((size_t)user_argc + 6, sizeof(char *));
    if (!new_argv ||
        asprintf(&conf_arg, "--conf=%s", cli_conf) < 0 ||
        asprintf(&dir_arg, "--lightning-dir=%s", default_data_dir) < 0 ||
        asprintf(&net_arg, "--network=%s", default_network) < 0) {
        fprintf(stderr, "lightning-cli: out of memory\n");
        free(new_argv);
        free(conf_arg);
        free(dir_arg);
        free(net_arg);
        return 2;
    }

    size_t pos = 0;
    new_argv[pos++] = (char *)cln_bin;
    new_argv[pos++] = conf_arg;
    new_argv[pos++] = dir_arg;
    new_argv[pos++] = net_arg;
    new_argv[pos++] = (char *)rpc_arg;
    for (int i = 0; i < user_argc; i++) {
        new_argv[pos++] = user_argv[i];
    }
    new_argv[pos] = NULL;

    execv(cln_bin, new_argv);
    fprintf(stderr, "lightning-cli: cannot exec '%s': %s\n", cln_bin, strerror(errno));
    free(new_argv);
    free(conf_arg);
    free(dir_arg);
    free(net_arg);
    return 127;
}

int main(int argc, char **argv) {
    if (argc < 7 || strcmp(argv[6], "--") != 0) {
        fprintf(stderr, "usage: lightning-cli-helper <bin> <conf> <user> <dataDir> <network> -- [args...]\n");
        return 2;
    }

    const char *cln_bin = argv[1];
    const char *cli_conf = argv[2];
    const char *cln_user = argv[3];
    const char *default_data_dir = argv[4];
    const char *default_network = argv[5];
    int user_argc = argc - 7;
    char **user_argv = argv + 7;

    struct parsed_args parsed = {
        .target_dir = default_data_dir,
        .target_net = default_network,
        .refused_opt = NULL,
        .allow_fallback = false,
    };
    parse_user_args(user_argc, user_argv, &parsed);

    if (parsed.refused_opt) {
        if (strcmp(parsed.refused_opt, "--conf") == 0) {
            fprintf(
                stderr,
                "lightning-cli: --conf is not supported; the wrapper sets lightning-dir, network and rpc-file itself, and a caller's config could still include other files. Pass other options on the command line\n"
            );
        } else {
            fprintf(
                stderr,
                "lightning-cli: --rpc-file is not supported; the wrapper always uses the checked socket in <dataDir>/<network>. To reach another node, run %s --conf=/dev/null --lightning-dir=<that node's dir> --rpc-file=<absolute path of its socket>\n",
                cln_bin
            );
        }
        return 2;
    }

    char rpc_arg[64];
    int sock_fd = open_verified_socket(cln_user, parsed.target_dir, parsed.target_net, parsed.allow_fallback);
    if (sock_fd >= 0) {
        int n = snprintf(rpc_arg, sizeof(rpc_arg), "--rpc-file=/proc/self/fd/%d", sock_fd);
        if (n < 0 || (size_t)n >= sizeof(rpc_arg)) {
            fprintf(stderr, "lightning-cli: rpc-file argument too long\n");
            close(sock_fd);
            return 2;
        }
    } else if (parsed.allow_fallback) {
        /* --help/-h, --version/-V, or offline `help <command>` takes effect;
         * if the parse missed, connecting to /dev/null still fails safely. */
        snprintf(rpc_arg, sizeof(rpc_arg), "--rpc-file=/dev/null");
    } else {
        return 2;
    }

    int rc = exec_lightning_cli(
        cln_bin, cli_conf, default_data_dir, default_network, rpc_arg, user_argc, user_argv
    );
    if (sock_fd >= 0) {
        close(sock_fd);
    }
    return rc;
}
