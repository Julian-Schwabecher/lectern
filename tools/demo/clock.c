// clock.dylib: the filmed copy of Lectern lives on the day in FILM_NOW (seconds since 1970). Its clock starts there and
// runs on at the usual speed, so a take looks the same whenever it is made. film.sh loads it into that copy only.
// Only the calls everything else is built on are replaced: CoreFoundation and Swift ask these, so their timers agree.
#include <stdlib.h>
#include <sys/time.h>
#include <time.h>

#define INTERPOSE(mine, real) \
    __attribute__((used)) static struct { const void *a, *b; } swap_##real __attribute__((section("__DATA,__interpose"))) = {(const void *)mine, (const void *)real};

static long shift(void) {
    static long by = 0;
    static int set = 0;
    if (!set) {
        struct timespec now;
        clock_gettime(CLOCK_REALTIME, &now);   // the real one: a library's own calls are not replaced
        const char *to = getenv("FILM_NOW");
        by = to ? atol(to) - now.tv_sec : 0;
        set = 1;
    }
    return by;
}
static int film_gettime(clockid_t id, struct timespec *t) {
    int r = clock_gettime(id, t);
    if (!r && id == CLOCK_REALTIME) t->tv_sec += shift();
    return r;
}
static int film_timeofday(struct timeval *t, void *zone) {
    int r = gettimeofday(t, zone);
    if (!r && t) t->tv_sec += shift();
    return r;
}
static time_t film_time(time_t *t) {
    time_t now = time(NULL) + shift();
    if (t) *t = now;
    return now;
}
INTERPOSE(film_gettime, clock_gettime)
INTERPOSE(film_timeofday, gettimeofday)
INTERPOSE(film_time, time)
