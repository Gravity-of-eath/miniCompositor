# 表面可见性控制实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 mc-compose 添加客户端主动控制的表面显示/隐藏机制，支持启动时隐藏、前后台切换、输入事件穿透。

**Architecture:** 双标志位方案（client_hidden + occluded + input_enabled），FULLSCREEN 自动单选，生命周期事件区分两种隐藏原因。

**Tech Stack:** C99, TLV 协议扩展, libmc/compositor/AWTK/LVGL

---

## 文件结构映射

### 核心数据结构和协议
- **Modify:** `compositor/surface.h:47-92` - 新增 3 个标志位
- **Modify:** `common/proto.h:45-90` - 新增协议常量（tags, messages, lifecycle states）
- **Modify:** `libmc/include/mc.h:64-146` - 新增 API 和标志定义

### libmc 客户端实现
- **Modify:** `libmc/src/surface.c:101-150` - 实现 show/hide/set_input_enabled
- **Create:** `libmc/src/visibility.c` - 可见性控制逻辑（新文件）

### compositor 服务端实现
- **Modify:** `compositor/transport.c:180-250` - 处理新消息类型（CL_SHOW/HIDE/SET_INPUT）
- **Modify:** `compositor/lifecycle.c:80-97` - 区分两种 HIDDEN 状态
- **Modify:** `compositor/input.c:11-41` - 检查 client_hidden 和 input_enabled
- **Modify:** `compositor/compose.c` - 跳过 client_hidden 表面
- **Modify:** `compositor/surface.c:65-130` - 初始化新标志位

### AWTK 封装
- **Modify:** `deps_source/T507/awtk/awtk-linux-fb/awtk-port/egl_devices/mc/egl_devices.c:80-98` - 新增封装 API

### LVGL 封装
- **Modify:** `ports/lvgl/lv_port_mc.h` - 新增函数声明
- **Modify:** `ports/lvgl/lv_port_mc.c` - 实现封装 API

### 测试和示例
- **Create:** `examples/test-visibility.c` - 9 种工况测试程序

---


## 任务分解

### 任务 1: 数据结构扩展

**Files:**
- Modify: `compositor/surface.h:47-92`
- Modify: `common/proto.h:45-90`
- Modify: `libmc/include/mc.h:64-146`

- [ ] **步骤 1: 扩展 mc_surface 结构体**

在 `compositor/surface.h` 的 `struct mc_surface` 中，在 `visible` 字段之前添加三个新标志位：

```c
struct mc_surface {
    // ... 现有字段 ...
    uint32_t focus_stamp;
    
    // 可见性控制（新增）
    uint8_t  client_hidden;   /* 1=客户端主动隐藏, 0=客户端允许显示 */
    uint8_t  occluded;        /* 1=被其他表面遮挡, 0=未遮挡 */
    uint8_t  input_enabled;   /* 1=接收输入事件（默认）, 0=输入穿透 */
    
    int      visible;         /* legacy 标志，保持兼容 */
    uint8_t  flip_y;
    // ... 其余字段 ...
};
```

- [ ] **步骤 2: 添加协议标签和消息类型**

在 `common/proto.h` 中添加新的协议常量：

```c
/* 在 MC_T_FLIP_Y (0x020A) 之后添加 */
#define MC_T_SURF_FLAGS        0x020B  /* u32: 表面创建标志 */
#define MC_T_INPUT_ENABLED     0x020C  /* u8: 输入使能状态 */

/* 在 MC_CL_BUS_UNSUB (0x12) 之后添加 */
#define MC_CL_SHOW             0x13    /* 显示表面 */
#define MC_CL_HIDE             0x14    /* 隐藏表面 */
#define MC_CL_SET_INPUT        0x15    /* 设置输入使能 */
```

- [ ] **步骤 3: 定义客户端 API 标志**

在 `libmc/include/mc.h` 中，在 `MC_SURF_FLAG_FLIP_Y` 之后添加：

```c
/* Surface create flags. Bit 0: client buffers are stored bottom-up... */
#define MC_SURF_FLAG_FLIP_Y            (1u << 0)
#define MC_SURF_FLAG_INITIALLY_HIDDEN  (1u << 1)  /* 启动时隐藏 */
#define MC_SURF_FLAG_NO_INPUT          (1u << 2)  /* 不接收输入事件 */
```

- [ ] **步骤 4: 扩展生命周期状态枚举**

在 `libmc/include/mc.h` 中修改 `mc_lifecycle_state_e`：

```c
typedef enum {
    MC_LIFECYCLE_VISIBLE            = 1,  /* 可见 */
    MC_LIFECYCLE_HIDDEN_OCCLUDED    = 2,  /* 被遮挡（保持值2向后兼容）*/
    MC_LIFECYCLE_SUSPENDED          = 3,  /* 预留 */
    MC_LIFECYCLE_RESUMED            = 4,  /* 预留 */
    MC_LIFECYCLE_HIDDEN_BY_USER     = 5,  /* 用户主动隐藏 */
} mc_lifecycle_state_e;

/* 向后兼容别名 */
#define MC_LIFECYCLE_HIDDEN  MC_LIFECYCLE_HIDDEN_OCCLUDED
```

- [ ] **步骤 5: 提交数据结构变更**

```bash
git add compositor/surface.h common/proto.h libmc/include/mc.h
git commit -m "feat: add surface visibility control data structures

- Add client_hidden, occluded, input_enabled flags to mc_surface
- Add MC_T_SURF_FLAGS, MC_CL_SHOW/HIDE/SET_INPUT protocol constants
- Add MC_SURF_FLAG_INITIALLY_HIDDEN, MC_SURF_FLAG_NO_INPUT
- Extend mc_lifecycle_state_e with HIDDEN_BY_USER and HIDDEN_OCCLUDED"
```

---

### 任务 2: libmc 客户端 API 实现

**Files:**
- Modify: `libmc/include/mc.h:85-116`
- Modify: `libmc/src/surface.c:147-200`

- [ ] **步骤 1: 声明新 API**

在 `libmc/include/mc.h` 中，在 `mc_surface_request_focus` 之后添加：

```c
/* 显示表面并获得焦点。
 * - 对 FULLSCREEN：自动隐藏其他所有 FULLSCREEN，实现单选。
 * - 对 POPUP：仅显示自己，不影响其他表面。
 * - 设置 client_hidden=0，触发 lifecycle 重新计算。
 * 返回 0 成功，负数为 MC_E_* 错误码。*/
int mc_surface_show(mc_surface_t *);

/* 隐藏表面并失去焦点。
 * - 设置 client_hidden=1，停止渲染和输入分发。
 * - 触发 lifecycle 事件：MC_LIFECYCLE_HIDDEN_BY_USER。
 * 返回 0 成功，负数为 MC_E_* 错误码。*/
int mc_surface_hide(mc_surface_t *);

/* 查询当前是否隐藏。返回 1=隐藏，0=未隐藏。*/
int mc_surface_is_hidden(mc_surface_t *);

/* 设置是否接收输入事件。
 * - enabled=1：接收事件（默认）。
 * - enabled=0：输入穿透，hit_test 跳过该表面。
 * 返回 0 成功，负数为 MC_E_* 错误码。*/
int mc_surface_set_input_enabled(mc_surface_t *, int enabled);

/* 查询是否接收输入。返回 1=接收，0=穿透。*/
int mc_surface_is_input_enabled(mc_surface_t *);
```

- [ ] **步骤 2: 实现 mc_surface_show**

在 `libmc/src/surface.c` 末尾添加：

```c
int mc_surface_show(mc_surface_t *sf)
{
    if (!sf) return MC_E_INVAL;
    if (!sf->ctx->alive) return MC_E_PROTO;
    
    uint8_t buf[64];
    struct mc_builder b;
    mc_builder_init(&b, buf, sizeof(buf));
    mc_put_u32(&b, MC_T_SID, sf->sid);
    
    uint32_t serial = mc_internal_next_serial(sf->ctx);
    size_t flen = mc_builder_finalize(&b, MC_CL_SHOW, serial);
    
    if (mc_send_frame(sf->ctx->sock, buf, flen, NULL, 0) < 0) {
        mc_internal_mark_dead(sf->ctx, "send CL_SHOW");
        return MC_E_PROTO;
    }
    return MC_OK;
}
```

- [ ] **步骤 3: 实现 mc_surface_hide**

```c
int mc_surface_hide(mc_surface_t *sf)
{
    if (!sf) return MC_E_INVAL;
    if (!sf->ctx->alive) return MC_E_PROTO;
    
    uint8_t buf[64];
    struct mc_builder b;
    mc_builder_init(&b, buf, sizeof(buf));
    mc_put_u32(&b, MC_T_SID, sf->sid);
    
    uint32_t serial = mc_internal_next_serial(sf->ctx);
    size_t flen = mc_builder_finalize(&b, MC_CL_HIDE, serial);
    
    if (mc_send_frame(sf->ctx->sock, buf, flen, NULL, 0) < 0) {
        mc_internal_mark_dead(sf->ctx, "send CL_HIDE");
        return MC_E_PROTO;
    }
    return MC_OK;
}
```

- [ ] **步骤 4: 实现 mc_surface_set_input_enabled**

```c
int mc_surface_set_input_enabled(mc_surface_t *sf, int enabled)
{
    if (!sf) return MC_E_INVAL;
    if (!sf->ctx->alive) return MC_E_PROTO;
    
    uint8_t buf[64];
    struct mc_builder b;
    mc_builder_init(&b, buf, sizeof(buf));
    mc_put_u32(&b, MC_T_SID, sf->sid);
    mc_put_u8(&b, MC_T_INPUT_ENABLED, enabled ? 1 : 0);
    
    uint32_t serial = mc_internal_next_serial(sf->ctx);
    size_t flen = mc_builder_finalize(&b, MC_CL_SET_INPUT, serial);
    
    if (mc_send_frame(sf->ctx->sock, buf, flen, NULL, 0) < 0) {
        mc_internal_mark_dead(sf->ctx, "send CL_SET_INPUT");
        return MC_E_PROTO;
    }
    return MC_OK;
}
```

- [ ] **步骤 5: 实现查询函数（占位）**

```c
int mc_surface_is_hidden(mc_surface_t *sf)
{
    /* 客户端无法直接查询服务端状态，返回占位值。
     * 实际状态通过 MC_EV_LIFECYCLE 事件通知。*/
    (void)sf;
    return 0;
}

int mc_surface_is_input_enabled(mc_surface_t *sf)
{
    (void)sf;
    return 1;  /* 默认启用 */
}
```

- [ ] **步骤 6: 修改 mc_surface_create_shm_ex 支持新标志**

在 `libmc/src/surface.c:101-145` 的 `mc_surface_create_shm_ex` 中，在发送 `MC_T_FLIP_Y` 之后添加：

```c
    if (flags & MC_SURF_FLAG_FLIP_Y) {
        mc_put_u8(&b, MC_T_FLIP_Y, 1);
    }
    /* 新增：发送表面标志 */
    if (flags & (MC_SURF_FLAG_INITIALLY_HIDDEN | MC_SURF_FLAG_NO_INPUT)) {
        mc_put_u32(&b, MC_T_SURF_FLAGS, flags);
    }
    uint32_t serial = mc_internal_next_serial(c);
```

- [ ] **步骤 7: 废弃 mc_surface_request_focus**

修改 `libmc/src/surface.c` 中的 `mc_surface_request_focus` 实现：

```c
int mc_surface_request_focus(mc_surface_t *sf)
{
    /* @deprecated 使用 mc_surface_show() 代替 */
    return mc_surface_show(sf);
}
```

在 `libmc/include/mc.h` 中为其添加注释：

```c
/* @deprecated 使用 mc_surface_show() 代替。
 * mc_surface_show() 包含了 request_focus 的语义（显示+获得焦点）。*/
int mc_surface_request_focus(mc_surface_t *);
```

- [ ] **步骤 8: 提交 libmc 实现**

```bash
git add libmc/include/mc.h libmc/src/surface.c
git commit -m "feat(libmc): implement surface visibility control APIs

- Add mc_surface_show/hide/set_input_enabled APIs
- Extend mc_surface_create_shm_ex to support INITIALLY_HIDDEN and NO_INPUT flags
- Deprecate mc_surface_request_focus in favor of mc_surface_show
- Add placeholder query functions (actual state from lifecycle events)"
```

---


### 任务 3: compositor 表面创建处理

**Files:**
- Modify: `compositor/surface.c:65-130`
- Modify: `compositor/transport.c:180-250`

- [ ] **步骤 1: 初始化表面标志位**

在 `compositor/surface.c` 的 `mc_surface_create` 函数中，在初始化 `visible` 字段之后添加：

```c
    sf->visible = 1;
    sf->flip_y = 0;
    sf->lc_state = 0;
    
    /* 初始化可见性控制标志（默认值）*/
    sf->client_hidden = 0;   /* 默认未隐藏 */
    sf->occluded = 0;        /* 初始未遮挡 */
    sf->input_enabled = 1;   /* 默认接收输入 */
    
    sf->n_buf = n_buf;
```

- [ ] **步骤 2: 处理创建时的标志**

在 `compositor/transport.c` 的 `handle_create_surface` 函数中，在处理 `MC_T_FLIP_Y` 之后添加：

```c
    uint8_t flip_y = 0;
    mc_get_u8(p, plen, MC_T_FLIP_Y, &flip_y);
    if (flip_y) sf->flip_y = 1;
    
    /* 处理表面创建标志 */
    uint32_t surf_flags = 0;
    if (mc_get_u32(p, plen, MC_T_SURF_FLAGS, &surf_flags) == 0) {
        if (surf_flags & (1u << 1)) {  /* MC_SURF_FLAG_INITIALLY_HIDDEN */
            sf->client_hidden = 1;
            LOG_I("surface sid=%u created with INITIALLY_HIDDEN", sf->sid);
        }
        if (surf_flags & (1u << 2)) {  /* MC_SURF_FLAG_NO_INPUT */
            sf->input_enabled = 0;
            LOG_I("surface sid=%u created with NO_INPUT", sf->sid);
        }
    }
```

- [ ] **步骤 3: 提交表面创建处理**

```bash
git add compositor/surface.c compositor/transport.c
git commit -m "feat(compositor): handle surface creation flags

- Initialize client_hidden, occluded, input_enabled with defaults
- Parse MC_T_SURF_FLAGS in CREATE_SURFACE handler
- Support INITIALLY_HIDDEN and NO_INPUT flags at creation time"
```

---

### 任务 4: compositor 显示/隐藏消息处理

**Files:**
- Modify: `compositor/transport.c:250-350`
- Modify: `compositor/lifecycle.c:49-97`

- [ ] **步骤 1: 实现 handle_show 函数**

在 `compositor/transport.c` 中，在 `handle_request_focus` 函数之后添加：

```c
static void handle_show(struct mc_server *srv, struct mc_client *c,
                        const void *p, size_t plen)
{
    uint32_t sid = 0;
    if (mc_get_u32(p, plen, MC_T_SID, &sid) != 0) {
        LOG_W("CL_SHOW: missing SID");
        return;
    }
    
    struct mc_surface *sf = mc_surface_get(srv, sid);
    if (!sf || sf->cid != c->cid) {
        LOG_W("CL_SHOW: sid=%u not found or wrong client", sid);
        return;
    }
    
    /* FULLSCREEN 单选：隐藏其他 FULLSCREEN */
    if (sf->role == 1 /* MC_ROLE_FULLSCREEN */) {
        for (int i = 0; i < MC_MAX_SURFACES; i++) {
            struct mc_surface *other = &srv->surfaces[i];
            if (other->sid && 
                other != sf && 
                other->role == 1 &&
                !other->client_hidden) {
                other->client_hidden = 1;
                LOG_I("show: auto-hide sid=%u (other FULLSCREEN)", other->sid);
            }
        }
    }
    
    /* 显示目标表面 */
    sf->client_hidden = 0;
    sf->focus_stamp = ++srv->focus_counter;
    LOG_I("show: sid=%u now visible, focus_stamp=%u", sf->sid, sf->focus_stamp);
    
    mc_lifecycle_recompute(srv);
    srv->dirty = 1;
}
```

- [ ] **步骤 2: 实现 handle_hide 函数**

```c
static void handle_hide(struct mc_server *srv, struct mc_client *c,
                        const void *p, size_t plen)
{
    uint32_t sid = 0;
    if (mc_get_u32(p, plen, MC_T_SID, &sid) != 0) {
        LOG_W("CL_HIDE: missing SID");
        return;
    }
    
    struct mc_surface *sf = mc_surface_get(srv, sid);
    if (!sf || sf->cid != c->cid) {
        LOG_W("CL_HIDE: sid=%u not found or wrong client", sid);
        return;
    }
    
    sf->client_hidden = 1;
    LOG_I("hide: sid=%u now hidden", sf->sid);
    
    mc_lifecycle_recompute(srv);
    srv->dirty = 1;
}
```

- [ ] **步骤 3: 实现 handle_set_input 函数**

```c
static void handle_set_input(struct mc_server *srv, struct mc_client *c,
                              const void *p, size_t plen)
{
    uint32_t sid = 0;
    uint8_t enabled = 1;
    
    if (mc_get_u32(p, plen, MC_T_SID, &sid) != 0) {
        LOG_W("CL_SET_INPUT: missing SID");
        return;
    }
    mc_get_u8(p, plen, MC_T_INPUT_ENABLED, &enabled);
    
    struct mc_surface *sf = mc_surface_get(srv, sid);
    if (!sf || sf->cid != c->cid) {
        LOG_W("CL_SET_INPUT: sid=%u not found or wrong client", sid);
        return;
    }
    
    sf->input_enabled = enabled ? 1 : 0;
    LOG_I("set_input: sid=%u input_enabled=%u", sf->sid, sf->input_enabled);
}
```

- [ ] **步骤 4: 注册消息处理器**

在 `compositor/transport.c` 的 `mc_server_on_client_msg` 函数中，在 `MC_CL_REQUEST_FOCUS` case 之后添加：

```c
    case MC_CL_REQUEST_FOCUS:
        handle_request_focus(s, c, p, plen);
        break;
    case MC_CL_SHOW:
        handle_show(s, c, p, plen);
        break;
    case MC_CL_HIDE:
        handle_hide(s, c, p, plen);
        break;
    case MC_CL_SET_INPUT:
        handle_set_input(s, c, p, plen);
        break;
    case MC_CL_ACK_LIFECYCLE:
```

- [ ] **步骤 5: 提交消息处理实现**

```bash
git add compositor/transport.c
git commit -m "feat(compositor): implement CL_SHOW/HIDE/SET_INPUT handlers

- Add handle_show with FULLSCREEN auto-hide logic
- Add handle_hide to set client_hidden flag
- Add handle_set_input to control input_enabled flag
- Register new message handlers in dispatch switch"
```

---

### 任务 5: 生命周期状态计算

**Files:**
- Modify: `compositor/lifecycle.c:49-97`

- [ ] **步骤 1: 修改 is_occluded 设置 occluded 标志**

在 `compositor/lifecycle.c` 的 `is_occluded` 函数末尾，添加标志位设置：

```c
static int is_occluded(const struct mc_server *srv, struct mc_surface *s)
{
    for (int i = 0; i < MC_MAX_SURFACES; i++) {
        const struct mc_surface *t = &srv->surfaces[i];
        if (t == s) continue;
        if (t->sid == 0 || !t->visible) continue;
        if (t->cur_scanout < 0) continue;
        if (t->z_order < s->z_order) continue;
        if (t->z_order == s->z_order && t->focus_stamp <= s->focus_stamp) continue;
        if (t->role != 1 /* FULLSCREEN */) continue;
        if (contains(t, s)) {
            s->occluded = 1;  /* 新增：设置遮挡标志 */
            return 1;
        }
    }
    s->occluded = 0;  /* 新增：清除遮挡标志 */
    return 0;
}
```

- [ ] **步骤 2: 修改 mc_lifecycle_recompute 区分两种 HIDDEN**

修改 `compositor/lifecycle.c` 的 `mc_lifecycle_recompute` 函数：

```c
void mc_lifecycle_recompute(struct mc_server *srv)
{
    for (int i = 0; i < MC_MAX_SURFACES; i++) {
        struct mc_surface *s = &srv->surfaces[i];
        if (s->sid == 0) continue;
        
        uint8_t want;
        if (s->client_hidden) {
            want = 5;  /* MC_LIFECYCLE_HIDDEN_BY_USER */
        } else if (is_occluded(srv, s)) {
            want = 2;  /* MC_LIFECYCLE_HIDDEN_OCCLUDED */
        } else {
            want = 1;  /* MC_LIFECYCLE_VISIBLE */
        }
        
        if (want == s->lc_state) continue;
        
        uint8_t prev = s->lc_state;
        s->lc_state = want;
        LOG_I("lifecycle: sid=%u %s -> %s",
              s->sid,
              prev ? name_of(prev) : "(init)",
              name_of(want));
        emit(client_for(srv, s), s->sid, want);
    }
}
```

- [ ] **步骤 3: 更新 name_of 函数**

在 `compositor/lifecycle.c` 中修改 `name_of` 函数：

```c
static const char *name_of(uint8_t st)
{
    switch (st) {
    case 1: return "VISIBLE";
    case 2: return "HIDDEN_OCCLUDED";
    case 3: return "SUSPENDED";
    case 4: return "RESUMED";
    case 5: return "HIDDEN_BY_USER";
    default: return "?";
    }
}
```

- [ ] **步骤 4: 提交生命周期逻辑**

```bash
git add compositor/lifecycle.c
git commit -m "feat(compositor): distinguish HIDDEN_BY_USER and HIDDEN_OCCLUDED

- Set occluded flag in is_occluded()
- Recompute lifecycle with client_hidden priority over occluded
- Update name_of() to show both hidden states
- Send distinct lifecycle events (5=BY_USER, 2=OCCLUDED)"
```

---


### 任务 6: 输入分发和合成渲染

**Files:**
- Modify: `compositor/input.c:11-41`
- Modify: `compositor/compose.c`

- [ ] **步骤 1: 修改 mc_input_hit_test 检查新标志**

在 `compositor/input.c` 的 `mc_input_hit_test` 函数中，在检查 TOAST 之后添加新检查：

```c
    for (int i = 0; i < n; i++) {
        struct mc_surface *sf = list[i];
        /* TOAST layer (role 4) is input-transparent... */
        if (sf->role == 4 /* MC_ROLE_TOAST */) continue;
        
        /* 跳过禁用输入的表面 */
        if (!sf->input_enabled) {
            LOG_D("hit_test: skip sid=%u (input disabled)", sf->sid);
            continue;
        }
        
        /* 跳过客户端隐藏的表面 */
        if (sf->client_hidden) {
            LOG_D("hit_test: skip sid=%u (client hidden)", sf->sid);
            continue;
        }
        
        int sx0 = sf->x, sy0 = sf->y;
        int sx1 = sx0 + sf->w, sy1 = sy0 + sf->h;
        if (x >= sx0 && x < sx1 && y >= sy0 && y < sy1) return sf;
    }
```

- [ ] **步骤 2: 查找 mc_surface_foreach_visible 函数**

运行命令查找 compose 中的遍历函数：

```bash
grep -n "mc_surface_foreach_visible\|for.*MC_MAX_SURFACES" compositor/compose.c | head -5
```

预期：找到遍历可见表面的循环位置

- [ ] **步骤 3: 修改合成循环跳过隐藏表面**

在 `compositor/compose.c` 中找到遍历表面的循环，添加 `client_hidden` 和 `occluded` 检查。

假设在 `mc_surface_foreach_visible` 函数中：

```c
void mc_surface_foreach_visible(struct mc_server *s,
                                int (*cb)(struct mc_surface *, void *),
                                void *user)
{
    for (int i = 0; i < MC_MAX_SURFACES; i++) {
        struct mc_surface *sf = &s->surfaces[i];
        if (sf->sid == 0) continue;
        if (!sf->visible) continue;  /* legacy 标志 */
        
        /* 跳过客户端隐藏的表面 */
        if (sf->client_hidden) continue;
        
        /* 优化：跳过被遮挡的表面（无需渲染）*/
        if (sf->occluded) continue;
        
        if (cb(sf, user)) break;
    }
}
```

- [ ] **步骤 4: 提交输入和合成修改**

```bash
git add compositor/input.c compositor/compose.c
git commit -m "feat(compositor): respect visibility flags in input and compose

- Skip input_enabled=0 and client_hidden=1 surfaces in hit_test
- Skip client_hidden and occluded surfaces in compose loop
- Add debug logs for skipped surfaces"
```

---

### 任务 7: AWTK 封装层

**Files:**
- Modify: `deps_source/T507/awtk/awtk-linux-fb/awtk-port/egl_devices/mc/egl_devices.c:80-200`

- [ ] **步骤 1: 添加 AWTK 封装 API 声明**

在 `egl_devices.c` 中，在 `lcd_linux_mc_is_hidden` 之后添加：

```c
/* 现有 API（保持不变）*/
void lcd_linux_mc_set_hidden(int h)
{
    g_hidden = h ? 1 : 0;
}

int lcd_linux_mc_is_hidden(void)
{
    return g_hidden;
}

/* 新增 API：显示/隐藏控制 */
void lcd_linux_mc_show(void)
{
    if (g_shared_mc_surf) {
        mc_surface_show(g_shared_mc_surf);
    }
}

void lcd_linux_mc_hide(void)
{
    if (g_shared_mc_surf) {
        mc_surface_hide(g_shared_mc_surf);
    }
}

int lcd_linux_mc_is_visible(void)
{
    /* 客户端无法直接查询，依赖 lifecycle 事件更新 g_hidden */
    return !g_hidden;
}

void lcd_linux_mc_set_input_enabled(int enabled)
{
    if (g_shared_mc_surf) {
        mc_surface_set_input_enabled(g_shared_mc_surf, enabled);
    }
}

int lcd_linux_mc_is_input_enabled(void)
{
    /* 默认启用，客户端无法直接查询 */
    return 1;
}
```

- [ ] **步骤 2: 处理新的 lifecycle 事件**

在 `egl_devices.c` 中找到处理 `MC_EV_LIFECYCLE` 的代码（通常在 input_thread_mc.c 或类似位置），确认它能正确处理新的状态值 5（HIDDEN_BY_USER）。

如果需要修改 `input_thread_mc.c`，添加对状态 5 的处理：

```c
case MC_EV_LIFECYCLE:
    if (ev.lc.state == 2 || ev.lc.state == 5) {  /* OCCLUDED or BY_USER */
        lcd_linux_mc_set_hidden(1);
    } else if (ev.lc.state == 1) {  /* VISIBLE */
        lcd_linux_mc_set_hidden(0);
    }
    break;
```

- [ ] **步骤 3: 提交 AWTK 封装**

```bash
git add deps_source/T507/awtk/awtk-linux-fb/awtk-port/egl_devices/mc/egl_devices.c
git add deps_source/T507/awtk/awtk-linux-fb/awtk-port/input_thread/input_thread_mc.c  # 如果修改了
git commit -m "feat(awtk): add surface visibility control wrapper APIs

- Add lcd_linux_mc_show/hide for foreground/background switching
- Add lcd_linux_mc_set_input_enabled for input control
- Handle MC_LIFECYCLE_HIDDEN_BY_USER (state 5) in event handler"
```

---

### 任务 8: LVGL 封装层

**Files:**
- Modify: `ports/lvgl/lv_port_mc.h`
- Modify: `ports/lvgl/lv_port_mc.c`

- [ ] **步骤 1: 添加 API 声明到头文件**

在 `ports/lvgl/lv_port_mc.h` 末尾，在 `#endif` 之前添加：

```c
/* 显示/隐藏控制（新增）*/
void lv_port_mc_show(void);
void lv_port_mc_hide(void);
int  lv_port_mc_is_visible(void);

/* 输入事件控制（新增）*/
void lv_port_mc_set_input_enabled(int enabled);
int  lv_port_mc_is_input_enabled(void);

#ifdef __cplusplus
}
#endif

#endif
```

- [ ] **步骤 2: 添加内部状态跟踪**

在 `ports/lvgl/lv_port_mc.c` 的全局变量区域添加：

```c
static mc_surface_t  *g_surf;
static int            g_w, g_h, g_stride;
static lv_display_t  *g_disp;

/* 内部状态跟踪（从 lifecycle 事件更新）*/
static volatile int g_is_hidden = 0;
```

- [ ] **步骤 3: 实现封装 API**

在 `ports/lvgl/lv_port_mc.c` 末尾添加：

```c
void lv_port_mc_show(void)
{
    if (g_surf) {
        mc_surface_show(g_surf);
    }
}

void lv_port_mc_hide(void)
{
    if (g_surf) {
        mc_surface_hide(g_surf);
    }
}

int lv_port_mc_is_visible(void)
{
    return !g_is_hidden;
}

void lv_port_mc_set_input_enabled(int enabled)
{
    if (g_surf) {
        mc_surface_set_input_enabled(g_surf, enabled);
    }
}

int lv_port_mc_is_input_enabled(void)
{
    return 1;  /* 默认启用 */
}
```

- [ ] **步骤 4: 更新 lifecycle 事件处理**

在 `ports/lvgl/lv_port_mc.c` 中找到 `mc_dispatch` 循环，更新 `MC_EV_LIFECYCLE` 处理：

```c
case MC_EV_LIFECYCLE:
    if (ev.lc.state == 2 || ev.lc.state == 5) {  /* OCCLUDED or BY_USER */
        g_is_hidden = 1;
    } else if (ev.lc.state == 1) {  /* VISIBLE */
        g_is_hidden = 0;
    }
    break;
```

- [ ] **步骤 5: 提交 LVGL 封装**

```bash
git add ports/lvgl/lv_port_mc.h ports/lvgl/lv_port_mc.c
git commit -m "feat(lvgl): add surface visibility control wrapper APIs

- Add lv_port_mc_show/hide for foreground/background switching
- Add lv_port_mc_set_input_enabled for input control
- Track hidden state from lifecycle events (state 2 and 5)"
```

---

### 任务 9: 测试程序

**Files:**
- Create: `examples/test-visibility.c`
- Modify: `examples/Makefile`

- [ ] **步骤 1: 创建测试程序骨架**

创建 `examples/test-visibility.c`：

```c
/*
 * test-visibility.c - 测试表面可见性控制的 9 种工况
 *
 * 用法：
 *   test-visibility --case N
 *
 * 工况：
 *   1: 后台 FULLSCREEN
 *   2: 后台 POPUP
 *   3: 前台 POPUP（无输入）
 *   4: 前台 POPUP（接收输入）
 *   5: 前台 FULLSCREEN
 *   6: 后台 FULLSCREEN
 *   7: 切换前后台 FULLSCREEN
 *   8: FULLSCREEN + 无输入 POPUP
 *   9: POPUP 和 FULLSCREEN 分别接收事件
 */

#include "mc.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void fill_surface(mc_surface_t *surf, uint32_t color)
{
    int stride;
    uint32_t *pixels = mc_surface_acquire(surf, &stride);
    if (!pixels) return;
    
    int w = mc_surface_n_buf(surf);  /* 获取宽度的占位 */
    /* 实际需要从 screen_info 或其他方式获取尺寸 */
    for (int i = 0; i < 400 * 300; i++) {
        pixels[i] = color;
    }
    
    mc_surface_commit(surf, NULL, 0);
}

int main(int argc, char **argv)
{
    if (argc < 3 || strcmp(argv[1], "--case") != 0) {
        printf("用法: %s --case N\n", argv[0]);
        return 1;
    }
    
    int test_case = atoi(argv[2]);
    mc_ctx_t *ctx = mc_connect("test-visibility");
    if (!ctx) {
        printf("连接 compositor 失败\n");
        return 1;
    }
    
    printf("运行测试工况 %d...\n", test_case);
    
    /* TODO: 实现各个测试工况 */
    
    mc_disconnect(ctx);
    return 0;
}
```

- [ ] **步骤 2: 实现工况 1-3**

在 `main` 函数中添加：

```c
    switch (test_case) {
    case 1: {  /* 后台 FULLSCREEN */
        mc_surface_t *fs = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2,
            MC_SURF_FLAG_INITIALLY_HIDDEN
        );
        printf("创建后台 FULLSCREEN sid=%u\n", /* 需要添加获取 sid 的方法 */);
        fill_surface(fs, 0xFF0000FF);  /* 蓝色 */
        sleep(3);
        printf("按 Ctrl+C 退出\n");
        pause();
        break;
    }
    case 2: {  /* 后台 POPUP */
        mc_surface_t *popup = mc_surface_create_shm_ex(
            ctx, 400, 300, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2,
            MC_SURF_FLAG_INITIALLY_HIDDEN
        );
        mc_surface_set_popup_pos(popup, 200, 150);
        fill_surface(popup, 0xFF00FF00);  /* 绿色 */
        sleep(3);
        pause();
        break;
    }
    case 3: {  /* 前台 POPUP 无输入 */
        mc_surface_t *popup = mc_surface_create_shm_ex(
            ctx, 400, 300, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2,
            MC_SURF_FLAG_NO_INPUT
        );
        mc_surface_set_popup_pos(popup, 200, 150);
        fill_surface(popup, 0xFFFF0000);  /* 红色 */
        printf("创建无输入 POPUP，触摸应穿透\n");
        sleep(5);
        pause();
        break;
    }
    /* 工况 4-9 待实现 */
    default:
        printf("未实现的测试工况 %d\n", test_case);
        break;
    }
```

- [ ] **步骤 3: 实现工况 4-6**

```c
    case 4: {  /* 前台 POPUP 接收输入 */
        mc_surface_t *popup = mc_surface_create_shm_ex(
            ctx, 400, 300, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2, 0
        );
        mc_surface_set_popup_pos(popup, 200, 150);
        fill_surface(popup, 0xFFFFFF00);  /* 黄色 */
        printf("创建接收输入的 POPUP，触摸会被拦截\n");
        sleep(5);
        pause();
        break;
    }
    case 5: {  /* 前台 FULLSCREEN */
        mc_surface_t *fs = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2, 0
        );
        fill_surface(fs, 0xFFFF00FF);  /* 洋红色 */
        printf("创建前台 FULLSCREEN\n");
        sleep(5);
        pause();
        break;
    }
    case 6: {  /* 后台 FULLSCREEN（同工况1）*/
        mc_surface_t *fs = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2,
            MC_SURF_FLAG_INITIALLY_HIDDEN
        );
        fill_surface(fs, 0xFF00FFFF);  /* 青色 */
        printf("后台 FULLSCREEN，调用 show 后应切到前台\n");
        sleep(2);
        mc_surface_show(fs);
        printf("已调用 show，应该可见\n");
        sleep(5);
        pause();
        break;
    }
```

- [ ] **步骤 4: 实现工况 7-9**

```c
    case 7: {  /* 切换前后台 FULLSCREEN */
        mc_surface_t *fs1 = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2, 0
        );
        mc_surface_t *fs2 = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2,
            MC_SURF_FLAG_INITIALLY_HIDDEN
        );
        fill_surface(fs1, 0xFFFF0000);  /* 红色 */
        fill_surface(fs2, 0xFF0000FF);  /* 蓝色 */
        
        printf("前台：红色，后台：蓝色\n");
        sleep(2);
        printf("切换到蓝色...\n");
        mc_surface_show(fs2);  /* 应自动隐藏 fs1 */
        sleep(2);
        printf("切换回红色...\n");
        mc_surface_show(fs1);  /* 应自动隐藏 fs2 */
        sleep(2);
        pause();
        break;
    }
    case 8: {  /* FULLSCREEN + 无输入 POPUP */
        mc_surface_t *fs = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2, 0
        );
        mc_surface_t *popup = mc_surface_create_shm_ex(
            ctx, 200, 100, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2,
            MC_SURF_FLAG_NO_INPUT
        );
        mc_surface_set_popup_pos(popup, 300, 250);
        
        fill_surface(fs, 0xFF404040);      /* 灰色背景 */
        fill_surface(popup, 0x80FF0000);   /* 半透明红色 */
        
        printf("POPUP 可见但不接收输入，点击应到达 FULLSCREEN\n");
        sleep(10);
        pause();
        break;
    }
    case 9: {  /* POPUP 和 FULLSCREEN 分别接收事件 */
        mc_surface_t *fs = mc_surface_create_shm_ex(
            ctx, 800, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2, 0
        );
        mc_surface_t *popup = mc_surface_create_shm_ex(
            ctx, 300, 200, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2, 0
        );
        mc_surface_set_popup_pos(popup, 250, 200);
        
        fill_surface(fs, 0xFF000080);      /* 深蓝色 */
        fill_surface(popup, 0xFFFFFFFF);   /* 白色 */
        
        printf("点击 POPUP 内 -> POPUP 接收；点击外 -> FULLSCREEN 接收\n");
        
        /* 事件循环 */
        mc_event_t ev;
        for (int i = 0; i < 20; i++) {
            if (mc_dispatch(ctx, &ev, 0) > 0) {
                if (ev.kind == MC_EV_TOUCH && ev.touch.state == 1) {
                    printf("TOUCH DOWN sid=%u at (%d,%d)\n", 
                           ev.sid, ev.touch.x, ev.touch.y);
                }
            }
            usleep(100000);
        }
        break;
    }
```

- [ ] **步骤 5: 更新 Makefile**

在 `examples/Makefile` 中添加：

```makefile
test-visibility: test-visibility.c $(LIBMC)
	$(CC) $(CFLAGS) -o $@ $< $(LIBMC) $(LDFLAGS)

.PHONY: all
all: demo-fullscreen demo-popup test-visibility
```

- [ ] **步骤 6: 编译测试**

```bash
make -C examples test-visibility
```

预期：编译成功，生成 `examples/test-visibility`

- [ ] **步骤 7: 提交测试程序**

```bash
git add examples/test-visibility.c examples/Makefile
git commit -m "test: add visibility control test program

- Implement 9 test cases covering all usage scenarios
- Test INITIALLY_HIDDEN, NO_INPUT flags
- Test show/hide switching and FULLSCREEN auto-hide
- Test input event distribution with mixed surfaces"
```

---


### 任务 10: 集成测试和验证

**Files:**
- Modify: `README.md`
- Modify: `docs/DESIGN.md`

- [ ] **步骤 1: 在 x86_64 上运行冒烟测试**

```bash
# 编译
make clean && make

# 启动 compositor（后台）
./build/mc-compositor --backend fb --socket /tmp/mc-test.sock &
COMPOSITOR_PID=$!

# 运行测试工况 1-9
for i in {1..9}; do
    echo "测试工况 $i..."
    timeout 3 ./build/test-visibility --case $i
    echo "工况 $i 完成"
done

# 清理
kill $COMPOSITOR_PID
```

预期：所有测试工况正常启动和退出，无崩溃

- [ ] **步骤 2: T507 真机测试准备**

编译 T507 版本：

```bash
source /develop/toolchain_t5sdk/environment-carbit.sh
make CROSS=1 clean
make CROSS=1
make CROSS=1 -C examples test-visibility
```

预期：编译成功，生成 aarch64 二进制

- [ ] **步骤 3: 部署到 T507**

```bash
adb push build/mc-compositor /data/mc_test/
adb push build/test-visibility /data/mc_test/
adb push build/libmc.a /data/mc_test/  # 如果需要
```

- [ ] **步骤 4: T507 真机运行测试**

```bash
# 启动 compositor
adb shell "cd /data/mc_test && ./mc-compositor --backend egl --socket /tmp/mc.sock &"

# 运行测试工况
for i in {1..9}; do
    adb shell "cd /data/mc_test && timeout 5 ./test-visibility --case $i"
done

# 停止 compositor
adb shell "killall mc-compositor"
```

预期：
- 工况 1,2,6: 表面创建但不显示
- 工况 3,8: POPUP 可见但触摸穿透
- 工况 4,9: POPUP 和 FULLSCREEN 正确接收事件
- 工况 5: FULLSCREEN 正常显示
- 工况 7: 前后台切换平滑，无残影

- [ ] **步骤 5: 测试 AWTK 集成**

```bash
# 启动隐藏的 AWTK 应用
adb shell "cd /data/mc_stack && MC_SURF_FLAGS=2 awtk-demo1 &"

# 几秒后调用 show（需要修改 demo1 添加控制接口或通过 bus 消息）
# 这一步可能需要额外的测试工具，先手动验证
```

- [ ] **步骤 6: 验证生命周期事件**

在 T507 上运行带日志的测试：

```bash
adb shell "cd /data/mc_test && MC_COMPOSE_TRACE=1 ./mc-compositor -v --backend egl --socket /tmp/mc.sock 2>&1 | grep -E 'lifecycle|show|hide'"
```

预期日志：
```
lifecycle: sid=1 (init) -> VISIBLE
show: sid=2 now visible, focus_stamp=2
lifecycle: sid=1 VISIBLE -> HIDDEN_BY_USER
lifecycle: sid=2 (init) -> VISIBLE
hide: sid=2 now hidden
lifecycle: sid=2 VISIBLE -> HIDDEN_BY_USER
```

- [ ] **步骤 7: 更新 README.md**

在 `README.md` 的 API 部分添加新功能说明：

```markdown
## 表面可见性控制

应用可以启动时隐藏，运行时动态显示/隐藏：

```c
// 后台启动
mc_surface_t *surf = mc_surface_create_shm_ex(
    ctx, w, h, fmt, MC_ROLE_FULLSCREEN, 2,
    MC_SURF_FLAG_INITIALLY_HIDDEN
);

// 需要时显示（自动获得焦点）
mc_surface_show(surf);

// 切换到后台
mc_surface_hide(surf);
```

**输入事件穿透：**

```c
// 创建可见但不接收输入的 POPUP（状态栏、通知等）
mc_surface_t *overlay = mc_surface_create_shm_ex(
    ctx, w, h, fmt, MC_ROLE_POPUP, 2,
    MC_SURF_FLAG_NO_INPUT
);

// 运行时动态控制
mc_surface_set_input_enabled(surf, 0);  // 禁用输入
mc_surface_set_input_enabled(surf, 1);  // 恢复输入
```

**AWTK/LVGL 封装：**

```c
// AWTK
lcd_linux_mc_show();
lcd_linux_mc_hide();
lcd_linux_mc_set_input_enabled(0);

// LVGL
lv_port_mc_show();
lv_port_mc_hide();
lv_port_mc_set_input_enabled(0);
```
```

- [ ] **步骤 8: 更新 docs/DESIGN.md**

在 `docs/DESIGN.md` 的架构部分添加可见性控制说明：

```markdown
## 表面可见性控制

### 三种状态标志

| 标志 | 控制者 | 用途 |
|------|--------|------|
| `client_hidden` | 客户端 (show/hide) | 应用级显示/隐藏 |
| `occluded` | compositor (遮挡检测) | 自动优化渲染 |
| `input_enabled` | 客户端 (set_input_enabled) | 输入事件穿透 |

最终可见性：`should_render = !client_hidden && !occluded && visible`

### FULLSCREEN 自动单选

调用 `mc_surface_show(fullscreen_surf)` 时，compositor 自动设置其他所有 FULLSCREEN 表面的 `client_hidden=1`，实现"同一时刻只有一个 FULLSCREEN 可见"的单选行为。

### 生命周期事件

区分两种隐藏原因：

- `MC_LIFECYCLE_HIDDEN_BY_USER` (5): 客户端调用 `hide()` 主动隐藏
- `MC_LIFECYCLE_HIDDEN_OCCLUDED` (2): 被其他表面完全遮挡
- `MC_LIFECYCLE_VISIBLE` (1): 可见

客户端根据不同状态做不同响应（如 BY_USER 时完全暂停渲染，OCCLUDED 时保持最后一帧）。
```

- [ ] **步骤 9: 提交文档更新**

```bash
git add README.md docs/DESIGN.md
git commit -m "docs: add surface visibility control documentation

- Document INITIALLY_HIDDEN and NO_INPUT flags usage
- Explain FULLSCREEN auto-hide behavior
- Document AWTK/LVGL wrapper APIs
- Add lifecycle event state distinction explanation"
```

---

### 任务 11: 清理和最终验证

**Files:**
- All modified files

- [ ] **步骤 1: 代码审查检查清单**

运行自查：

```bash
# 检查所有新增的协议常量是否有文档
grep -r "MC_CL_SHOW\|MC_CL_HIDE\|MC_CL_SET_INPUT" --include="*.h" --include="*.c" | wc -l

# 检查是否有未初始化的标志位
grep -n "client_hidden\|occluded\|input_enabled" compositor/surface.c

# 检查是否有内存泄漏风险（新增的 malloc/free）
git diff HEAD~10 --stat | grep -E "\.c$" | while read file _; do
    echo "=== $file ==="
    git diff HEAD~10 "$file" | grep -E "malloc|free|calloc"
done
```

- [ ] **步骤 2: 运行完整构建**

```bash
# 清理构建
make clean
rm -rf build/

# x86_64 构建
make
make -C examples

# T507 交叉编译
source /develop/toolchain_t5sdk/environment-carbit.sh
make CROSS=1
make CROSS=1 -C examples
```

预期：无编译错误或警告

- [ ] **步骤 3: 检查向后兼容性**

测试旧代码路径：

```bash
# 使用旧 API 创建表面（不带新标志）
./build/demo-fullscreen --socket /tmp/mc.sock &
./build/demo-popup --socket /tmp/mc.sock &

# 验证它们正常显示和交互
sleep 5
killall demo-fullscreen demo-popup
```

预期：旧代码路径无影响，表面正常创建和显示

- [ ] **步骤 4: 性能回归测试**

在 T507 上测试合成性能：

```bash
adb shell "cd /data/mc_stack && MC_COMPOSE_TRACE=1 ./start.sh"
# 观察日志中的 compose 耗时，应与修改前相近（±10%）
```

预期：新增的 `client_hidden` 和 `input_enabled` 检查为 O(1)，不影响性能

- [ ] **步骤 5: 内存占用检查**

```bash
# 启动 4 个应用，检查 compositor 内存
adb shell "ps | grep mc-compositor"
# RSS 应增加 <1KB（3 个 uint8_t * 32 surfaces = 96 字节）
```

- [ ] **步骤 6: 创建最终提交**

如果有遗漏的小修改，创建一个清理提交：

```bash
git add -A
git commit -m "chore: final cleanup for surface visibility control

- Fix missing includes
- Adjust log levels
- Minor style fixes"
```

- [ ] **步骤 7: 推送到远程（如果需要）**

```bash
git log --oneline -15  # 确认提交历史
# git push origin main  # 根据项目流程决定是否推送
```

- [ ] **步骤 8: 标记里程碑**

```bash
git tag -a v1.1.0-visibility-control -m "Add surface visibility control feature

- Client-controlled show/hide
- FULLSCREEN auto-hide
- Input event pass-through
- Lifecycle event distinction (BY_USER vs OCCLUDED)
- AWTK/LVGL wrappers"

# git push origin v1.1.0-visibility-control
```

---

## 验收标准

**功能完整性：**
- ✅ 9 种工况全部通过测试
- ✅ AWTK 和 LVGL 封装 API 可用
- ✅ 生命周期事件正确区分两种 HIDDEN 状态
- ✅ FULLSCREEN 自动单选生效

**性能指标：**
- ✅ 合成性能无明显下降（<10% 回归）
- ✅ 内存占用增加 <1KB

**向后兼容：**
- ✅ 旧客户端代码无需修改仍可运行
- ✅ 旧协议消息被 compositor 正确忽略

**文档完整：**
- ✅ README 包含使用示例
- ✅ docs/DESIGN.md 包含架构说明
- ✅ 代码注释清晰

---

## 实现时间估算

| 任务 | 预计时间 |
|------|---------|
| 任务 1: 数据结构扩展 | 30 分钟 |
| 任务 2: libmc API 实现 | 45 分钟 |
| 任务 3: compositor 创建处理 | 30 分钟 |
| 任务 4: 显示/隐藏消息处理 | 45 分钟 |
| 任务 5: 生命周期状态计算 | 30 分钟 |
| 任务 6: 输入分发和合成 | 30 分钟 |
| 任务 7: AWTK 封装 | 30 分钟 |
| 任务 8: LVGL 封装 | 30 分钟 |
| 任务 9: 测试程序 | 60 分钟 |
| 任务 10: 集成测试和验证 | 90 分钟 |
| 任务 11: 清理和最终验证 | 30 分钟 |
| **总计** | **7.5 小时** |

---

## 故障排查指南

### 问题 1: 表面创建后立即显示（INITIALLY_HIDDEN 无效）

**症状：** 带 `MC_SURF_FLAG_INITIALLY_HIDDEN` 创建的表面仍然可见

**排查步骤：**
1. 检查 `compositor/transport.c` 是否正确解析 `MC_T_SURF_FLAGS`
2. 检查 `sf->client_hidden` 是否在创建时被设置为 1
3. 检查 compositor 日志：`grep "INITIALLY_HIDDEN" /tmp/compositor.log`

**常见原因：**
- libmc 未发送 `MC_T_SURF_FLAGS` 字段
- compositor 未正确处理该字段
- `mc_surface_foreach_visible` 未检查 `client_hidden`

---

### 问题 2: show() 后表面仍不可见

**症状：** 调用 `mc_surface_show()` 后表面没有显示

**排查步骤：**
1. 检查 compositor 是否收到 `MC_CL_SHOW` 消息：`grep "CL_SHOW" /tmp/compositor.log`
2. 检查 `client_hidden` 是否被清零
3. 检查 lifecycle 事件是否发送：`grep "lifecycle.*VISIBLE" /tmp/compositor.log`
4. 检查是否被其他表面遮挡（`occluded=1`）

**常见原因：**
- libmc 发送消息失败（socket 断开）
- compositor 未注册 `MC_CL_SHOW` 处理器
- `mc_lifecycle_recompute` 未被调用

---

### 问题 3: 输入穿透无效

**症状：** 带 `MC_SURF_FLAG_NO_INPUT` 的表面仍然接收触摸事件

**排查步骤：**
1. 检查 `input_enabled` 标志是否被设置为 0
2. 检查 `mc_input_hit_test` 是否跳过 `input_enabled=0` 的表面
3. 检查日志：`grep "hit_test: skip.*input disabled" /tmp/compositor.log`

**常见原因：**
- `mc_input_hit_test` 中检查顺序错误（在边界检查之后才检查标志）
- 标志位未正确初始化

---

### 问题 4: FULLSCREEN 单选失败

**症状：** 多个 FULLSCREEN 同时可见

**排查步骤：**
1. 检查 `handle_show` 是否正确遍历其他 FULLSCREEN
2. 检查日志：`grep "auto-hide.*FULLSCREEN" /tmp/compositor.log`
3. 检查其他表面的 `client_hidden` 是否被设置为 1

**常见原因：**
- `handle_show` 中的角色检查条件错误（`role != 1` 而非 `role == 1`）
- 循环中跳过了某些表面

---

## 下一步工作（未来扩展）

1. **POPUP 父子关联**：协议添加 `parent_sid`，父隐藏时子自动隐藏
2. **分组可见性**：支持 `mc_surface_group_show(group_id)`
3. **动画过渡**：`mc_surface_show_animated(surf, duration_ms)`
4. **资源压力策略**：实现真正的 SUSPENDED/RESUMED 状态

---

**计划完成。请选择执行方式：**

1. **Subagent-Driven（推荐）** - 每个任务派发独立 subagent，任务间审查，快速迭代
2. **Inline Execution** - 在当前会话中批量执行，设置检查点进行审查

选择哪种方式？
