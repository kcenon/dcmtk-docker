// Linux regression for #115 & #143: concurrent allocators must re-seed per PID
// across fork(), reserve distinct paths atomically on first attempt, and set mode 0640.
#include "dcmtk/config/osconfig.h"
#include "dcmtk/dcmqrdb/dcmqrdbi.h"
#include "dcmtk/dcmdata/dcuid.h"
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <set>
#include <string>
#include <vector>

static std::string base_name(const std::string &path)
{
    const size_t pos = path.find_last_of('/');
    return pos == std::string::npos ? path : path.substr(pos + 1);
}

int main()
{
    char directory[] = "/tmp/dcmtk-reservation-XXXXXX";
    if (!mkdtemp(directory)) return 1;
    const mode_t cur_umask = umask(0);
    umask(cur_umask);
    const mode_t expected_mode = static_cast<mode_t>(0640) & ~cur_umask;

    const int workers = 16, allocations = 8;
    // Initialize the shared index and per-worker isolated dirs before fork().
    {
        OFCondition status;
        DcmQueryRetrieveIndexDatabaseHandle db(directory, 200, 1024 * 1024, status);
        if (status.bad()) return 1;
        for (int w = 0; w < workers; ++w)
        {
            char child_dir[512];
            std::snprintf(child_dir, sizeof(child_dir), "%s/w_%d", directory, w);
            if (mkdir(child_dir, 0755) != 0) return 1;
            DcmQueryRetrieveIndexDatabaseHandle child_db(child_dir, 200, 1024 * 1024, status);
            if (status.bad()) return 1;
        }
    }

    int start[2], results[2];
    if (pipe(start) || pipe(results)) return 1;
    std::vector<pid_t> children;
    for (int w = 0; w < workers; ++w)
    {
        pid_t pid = fork();
        if (pid < 0) return 1;
        if (!pid)
        {
            close(start[1]); close(results[0]);
            char token;
            if (read(start[0], &token, 1) != 1) _exit(1);

            char child_dir[512], first_name[512], first_uid[80], record[600];
            std::snprintf(child_dir, sizeof(child_dir), "%s/w_%d", directory, w);
            OFCondition status;
            {
                DcmQueryRetrieveIndexDatabaseHandle probe_db(child_dir, 200, 1024 * 1024, status);
                if (status.bad()) _exit(1);
                std::snprintf(first_uid, sizeof(first_uid), "1.2.826.0.1.3680043.8.499.89.%d", w + 1);
                if (probe_db.makeNewStoreFileName(UID_CTImageStorage, first_uid, first_name, sizeof(first_name)).bad())
                    _exit(1);
                int n = std::snprintf(record, sizeof(record), "B\t%s\n", first_name);
                if (write(results[1], record, n) != n) _exit(1);
            }

            DcmQueryRetrieveIndexDatabaseHandle db(directory, 200, 1024 * 1024, status);
            if (status.bad()) _exit(1);
            for (int i = 0; i < allocations; ++i)
            {
                char name[512], uid[80];
                std::snprintf(uid, sizeof(uid), "1.2.826.0.1.3680043.8.499.90.%d.%d", w + 1, i + 1);
                if (db.makeNewStoreFileName(UID_CTImageStorage, uid, name, sizeof(name)).bad()) _exit(1);
                struct stat st;
                const int reserved = stat(name, &st) == 0 && S_ISREG(st.st_mode);
                const int mode_ok = reserved && ((st.st_mode & 0777) == expected_mode);
                int n = std::snprintf(record, sizeof(record), "R\t%d\t%d\t%s\n", reserved, mode_ok, name);
                if (write(results[1], record, n) != n) _exit(1);
            }
            _exit(0);
        }
        children.push_back(pid);
    }
    close(start[0]); close(results[1]);
    for (int w = 0; w < workers; ++w)
        if (write(start[1], "x", 1) != 1) return 1;
    close(start[1]);

    FILE *stream = fdopen(results[0], "r");
    if (!stream) return 1;
    std::set<std::string> names, first_bases, cleanup_files;
    int reserved = 0, mode_ok = 0, count = 0, failed = 0;
    char line[600];
    while (std::fgets(line, sizeof(line), stream))
    {
        size_t len = std::strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
        if (line[0] == 'B' && line[1] == '\t')
        {
            std::string path(line + 2);
            cleanup_files.insert(path);
            first_bases.insert(base_name(path));
        }
        else if (line[0] == 'R' && line[1] == '\t' && len >= 6)
        {
            ++count;
            reserved += line[2] == '1';
            mode_ok += line[4] == '1';
            std::string name(line + 6);
            names.insert(name);
            cleanup_files.insert(name);
        }
    }
    std::fclose(stream);
    for (pid_t pid : children)
    {
        int status;
        if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status)) ++failed;
    }
    std::printf("allocations=%d unique=%zu first_unique=%zu mode_ok=%d reserved=%d child_failures=%d expected=%d\n",
                count, names.size(), first_bases.size(), mode_ok, reserved, failed, workers * allocations);
    for (const auto &path : cleanup_files) unlink(path.c_str());
    for (int w = 0; w < workers; ++w)
    {
        char child_dir[512];
        std::snprintf(child_dir, sizeof(child_dir), "%s/w_%d", directory, w);
        unlink((std::string(child_dir) + "/index.dat").c_str());
        rmdir(child_dir);
    }
    unlink((std::string(directory) + "/index.dat").c_str());
    rmdir(directory);
    return count == workers * allocations
        && names.size() == static_cast<size_t>(count)
        && first_bases.size() == static_cast<size_t>(workers)
        && mode_ok == count
        && reserved == count
        && failed == 0 ? 0 : 1;
}
