#include "backend.h"
#include "compose.h"
#include "surface.h"
#include "transport.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>

int g_log_level = 0;

static uint8_t s_fb[4U * 4U * 4U];
static int s_present_count;

int mc_alloc_is_dmabuf(void)
{
    return 0;
}

int mc_surface_latch_pending(struct mc_surface *sf)
{
    (void)sf;
    return 0;
}

static uint8_t *test_get_buffer(struct mc_backend *be)
{
    (void)be;
    return s_fb;
}

static int test_present(struct mc_backend *be)
{
    (void)be;
    ++s_present_count;
    return 0;
}

int main(void)
{
    struct mc_backend backend;
    struct mc_server server;
    size_t i;

    memset(&backend, 0, sizeof(backend));
    backend.name = "test";
    backend.get_buffer = test_get_buffer;
    backend.present = test_present;

    memset(&server, 0, sizeof(server));
    server.screen_w = 4U;
    server.screen_h = 4U;
    server.fb_stride = 4 * 4;
    server.backend = &backend;

    memset(s_fb, 0xA5, sizeof(s_fb));
    mc_compose_frame(&server, &backend);

    if (s_present_count != 1)
    {
        fprintf(stderr, "expected idle compose to present once, present=%d\n", s_present_count);
        return 1;
    }

    for (i = 0U; i < sizeof(s_fb); ++i)
    {
        if (s_fb[i] != 0U)
        {
            fprintf(stderr, "expected idle compose to clear transparent byte %zu, got 0x%02X\n", i, s_fb[i]);
            return 1;
        }
    }

    return 0;
}
