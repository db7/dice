/* SPDX-License-Identifier: 0BSD */
#include <errno.h>
#include <pthread.h>
#include <stdint.h>

#include <dice/chains/intercept.h>
#include <dice/ensure.h>
#include <dice/events/pthread.h>
#include <dice/mempool.h>
#include <dice/module.h>

static uintptr_t trampoline_address;
static unsigned before, after, starts, exits;
static int recovering, result, token;

static void *
replacement_worker(void *arg)
{
    ensure(arg == &token);
    return arg;
}

static void *
worker(void *arg)
{
    (void)arg;
    return NULL;
}

static int
fail_create(pthread_t *thread, const pthread_attr_t *attr,
            void *(*start)(void *), void *arg)
{
    (void)thread;
    (void)attr;
    (void)start;
    trampoline_address = (uintptr_t)arg;
    return EAGAIN;
}

PS_SUBSCRIBE(CHAIN_INTERCEPT_BEFORE, EVENT_THREAD_CREATE, {
    struct pthread_create_event *ev = event;
    ensure(ev->run == worker);
    before++;
    if (recovering) {
        ev->run = replacement_worker;
        ev->arg = &token;
    } else {
        ev->func = fail_create;
    }
})

PS_SUBSCRIBE(CHAIN_INTERCEPT_AFTER, EVENT_THREAD_CREATE, {
    struct pthread_create_event *ev = event;
    ensure(before == after + 1);
    result = ev->ret;
    after++;
})

PS_SUBSCRIBE(CHAIN_INTERCEPT_EVENT, EVENT_THREAD_START, { starts++; })
PS_SUBSCRIBE(CHAIN_INTERCEPT_EVENT, EVENT_THREAD_EXIT, { exits++; })

static void
failed_create(unsigned attempts)
{
    pthread_t thread;
    ensure(pthread_create(&thread, NULL, worker, NULL) == EAGAIN);
    ensure(result == EAGAIN && before == attempts && after == attempts);
    ensure(starts == 0 && exits == 0);
}

int
main(void)
{
    failed_create(1);
    uintptr_t first = trampoline_address;
    ensure(first != 0);

    trampoline_address = 0;
    failed_create(2);
    ensure(trampoline_address == first);

    /* Match the trampoline's function pointer and argument to reserve one
     * allocation in its pool bucket for the recovery call. */
    size_t size   = sizeof(&worker) + sizeof(void *);
    void *reserve = mempool_alloc(size);
    ensure(reserve != NULL);
    while (mempool_alloc(1024 * 1024) != NULL) {}
    while (mempool_alloc(size) != NULL) {}
    trampoline_address = 0;
    failed_create(3);
    ensure(trampoline_address == 0);

    mempool_free(reserve);
    recovering = 1;
    pthread_t thread;
    void *returned;
    ensure(pthread_create(&thread, NULL, worker, NULL) == 0);
    ensure(result == 0 && before == 4 && after == 4);
    ensure(pthread_join(thread, &returned) == 0);
    ensure(returned == &token && starts == 1 && exits == 1);
    return 0;
}
