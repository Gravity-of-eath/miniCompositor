# 表面可见性控制设计

**日期**: 2026-06-29  
**版本**: 1.0  
**状态**: 待审查

## 概述

为 mc-compose 添加客户端主动控制的表面显示/隐藏机制，支持应用启动时隐藏、运行时前后台切换、输入事件穿透等能力。解决"应用启动慢但不能提前显示"的业务需求。

## 目标

1. **启动与显示分离**：应用可以启动时隐藏，预加载完成后快速显示
2. **前后台切换**：FULLSCREEN 应用支持显示/隐藏，焦点和事件分发跟随
3. **输入事件控制**：表面可以设置为"可见但不接收事件"（输入穿透）
4. **自动单选**：同一时刻只有一个 FULLSCREEN 应用可见（自动互斥）
5. **清晰的生命周期事件**：区分"用户主动隐藏"和"被遮挡"两种状态

## 非目标

- 不改变现有遮挡检测逻辑（保持向后兼容）
- 不涉及 TOAST 层（已有独立守护进程机制）
- 不支持多个 FULLSCREEN 同时显示（业务不需要）

## 架构设计

### 核心机制：双标志位方案

在 `struct mc_surface` 中新增三个标志位：

```c
struct mc_surface {
    // ... 现有字段 ...
    
    uint8_t client_hidden;   // 1=客户端主动隐藏, 0=客户端允许显示
    uint8_t occluded;        // 1=被其他表面遮挡, 0=未遮挡
    uint8_t input_enabled;   // 1=接收输入事件（默认）, 0=输入穿透
};
```

**最终可见性计算：**
```c
bool should_render = !client_hidden && !occluded && visible;
bool should_receive_input = should_render && input_enabled;
```

### 状态分离的优点

| 标志 | 由谁控制 | 用途 |
|------|---------|------|
| `client_hidden` | 客户端（show/hide API） | 应用级可见性控制 |
| `occluded` | compositor（lifecycle_recompute） | 自动遮挡检测 |
| `input_enabled` | 客户端（创建标志+API） | 输入事件穿透控制 |

清晰分离三种关注点，互不干扰，便于调试和扩展。

## API 设计

### libmc 层 API

#### 1. 创建标志

```c
// mc.h
#define MC_SURF_FLAG_FLIP_Y            (1u << 0)  // 现有
#define MC_SURF_FLAG_INITIALLY_HIDDEN  (1u << 1)  // 新增：启动时隐藏
#define MC_SURF_FLAG_NO_INPUT          (1u << 2)  // 新增：不接收输入
```

**用法示例：**
```c
// 后台启动的 FULLSCREEN 应用
mc_surface_t *surf = mc_surface_create_shm_ex(
    ctx, w, h, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2,
    MC_SURF_FLAG_INITIALLY_HIDDEN
);

// 信息展示类 POPUP（可见但不可交互）
mc_surface_t *info = mc_surface_create_shm_ex(
    ctx, w, h, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2,
    MC_SURF_FLAG_NO_INPUT
);
```

#### 2. 运行时控制 API

```c
// mc.h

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

/* 查询当前是否隐藏。
 * 返回 1=隐藏（client_hidden=1），0=未隐藏。*/
int mc_surface_is_hidden(mc_surface_t *);

/* 设置是否接收输入事件。
 * - enabled=1：接收事件（默认行为）。
 * - enabled=0：输入穿透，hit_test 跳过该表面。
 * 返回 0 成功，负数为 MC_E_* 错误码。*/
int mc_surface_set_input_enabled(mc_surface_t *, int enabled);

/* 查询是否接收输入。
 * 返回 1=接收，0=穿透。*/
int mc_surface_is_input_enabled(mc_surface_t *);
```

#### 3. 废弃的 API

```c
// mc.h
/* @deprecated 使用 mc_surface_show() 代替。
 * mc_surface_show() 包含了 request_focus 的语义（显示+获得焦点）。
 * 该函数保留以维持向后兼容，内部实现为调用 mc_surface_show()。*/
int mc_surface_request_focus(mc_surface_t *);
```

### AWTK 封装 API

```c
// deps_source/T507/awtk/awtk-linux-fb/awtk-port/egl_devices/mc/egl_devices.c

/* 显示 AWTK 应用（前台）。
 * 调用 mc_surface_show()，触发 FULLSCREEN 单选。*/
void lcd_linux_mc_show(void);

/* 隐藏 AWTK 应用（后台）。
 * 调用 mc_surface_hide()，停止渲染和输入。*/
void lcd_linux_mc_hide(void);

/* 查询当前可见性。
 * 返回 1=可见，0=隐藏。*/
int lcd_linux_mc_is_visible(void);

/* 设置是否接收输入事件。*/
void lcd_linux_mc_set_input_enabled(int enabled);

/* 查询是否接收输入。*/
int lcd_linux_mc_is_input_enabled(void);
```

**现有 API 保持不变：**
```c
void lcd_linux_mc_set_hidden(int h);  // 内部使用，由 lifecycle 事件调用
int  lcd_linux_mc_is_hidden(void);    // 内部查询 g_hidden
```

### LVGL 封装 API

```c
// ports/lvgl/lv_port_mc.h

/* 显示 LVGL 应用。*/
void lv_port_mc_show(void);

/* 隐藏 LVGL 应用。*/
void lv_port_mc_hide(void);

/* 查询可见性。*/
int lv_port_mc_is_visible(void);

/* 设置输入使能。*/
void lv_port_mc_set_input_enabled(int enabled);

/* 查询输入使能。*/
int lv_port_mc_is_input_enabled(void);
```

## 协议扩展

### 1. 创建表面协议（CL_CREATE）

```c
// common/proto.h
enum {
    // ... 现有字段 ...
    MC_T_SURF_FLAGS = 24,  // 新增：uint32_t，表面创建标志
};
```

**客户端发送：**
```c
mc_put_u32(&b, MC_T_SURF_FLAGS, flags);  // MC_SURF_FLAG_*
```

**compositor 处理：**
```c
if (flags & MC_SURF_FLAG_INITIALLY_HIDDEN) {
    sf->client_hidden = 1;
}
if (flags & MC_SURF_FLAG_NO_INPUT) {
    sf->input_enabled = 0;
} else {
    sf->input_enabled = 1;  // 默认接收输入
}
```

### 2. 显示/隐藏协议

```c
// common/proto.h
enum {
    // ... 现有消息 ...
    MC_CL_SHOW       = 14,  // 新增：显示表面
    MC_CL_HIDE       = 15,  // 新增：隐藏表面
    MC_CL_SET_INPUT  = 16,  // 新增：设置输入使能
};
```

**CL_SHOW 消息格式：**
```c
MC_T_SID: uint32_t  // 要显示的表面 ID
```

**CL_HIDE 消息格式：**
```c
MC_T_SID: uint32_t  // 要隐藏的表面 ID
```

**CL_SET_INPUT 消息格式：**
```c
MC_T_SID: uint32_t      // 表面 ID
MC_T_INPUT_ENABLED: u8  // 1=接收输入，0=穿透
```

### 3. 生命周期事件扩展（SV_LIFECYCLE）

```c
// libmc/include/mc.h
typedef enum {
    MC_LIFECYCLE_VISIBLE            = 1,  // 现有：可见
    MC_LIFECYCLE_HIDDEN_OCCLUDED    = 2,  // 重命名：被遮挡
    MC_LIFECYCLE_SUSPENDED          = 3,  // 现有：预留
    MC_LIFECYCLE_RESUMED            = 4,  // 现有：预留
    MC_LIFECYCLE_HIDDEN_BY_USER     = 5,  // 新增：用户主动隐藏
} mc_lifecycle_state_e;
```

**向后兼容处理：**
- 旧值 `MC_LIFECYCLE_HIDDEN = 2` 保持数值不变
- 新代码使用 `MC_LIFECYCLE_HIDDEN_OCCLUDED` 和 `MC_LIFECYCLE_HIDDEN_BY_USER` 区分
- 旧客户端仍然识别值 `2` 为 HIDDEN（语义兼容）

## 核心逻辑实现

### 1. FULLSCREEN 单选逻辑

```c
// compositor/transport.c - 处理 CL_SHOW
void handle_show(struct mc_server *srv, struct mc_surface *sf) {
    if (sf->role == MC_ROLE_FULLSCREEN) {
        // 隐藏所有其他 FULLSCREEN
        for (int i = 0; i < MC_MAX_SURFACES; i++) {
            struct mc_surface *other = &srv->surfaces[i];
            if (other->sid && 
                other != sf && 
                other->role == MC_ROLE_FULLSCREEN &&
                !other->client_hidden) {
                other->client_hidden = 1;
                emit_lifecycle(other, MC_LIFECYCLE_HIDDEN_BY_USER);
            }
        }
    }
    
    // 显示目标表面
    sf->client_hidden = 0;
    sf->focus_stamp = ++srv->focus_counter;  // 更新焦点
    mc_lifecycle_recompute(srv);
}
```

### 2. 生命周期重新计算

```c
// compositor/lifecycle.c
void mc_lifecycle_recompute(struct mc_server *srv) {
    for (int i = 0; i < MC_MAX_SURFACES; i++) {
        struct mc_surface *s = &srv->surfaces[i];
        if (s->sid == 0) continue;
        
        uint8_t want;
        if (s->client_hidden) {
            want = MC_LIFECYCLE_HIDDEN_BY_USER;
        } else if (is_occluded(srv, s)) {
            want = MC_LIFECYCLE_HIDDEN_OCCLUDED;
        } else {
            want = MC_LIFECYCLE_VISIBLE;
        }
        
        if (want != s->lc_state) {
            s->lc_state = want;
            emit(client_for(srv, s), s->sid, want);
        }
    }
}
```

### 3. 输入分发逻辑

```c
// compositor/input.c
struct mc_surface *mc_input_hit_test(struct mc_server *s, int x, int y) {
    // ... 现有排序逻辑 ...
    
    for (int i = 0; i < n; i++) {
        struct mc_surface *sf = list[i];
        
        // 跳过 TOAST（现有逻辑）
        if (sf->role == MC_ROLE_TOAST) continue;
        
        // 新增：跳过禁用输入的表面
        if (!sf->input_enabled) continue;
        
        // 新增：跳过客户端隐藏的表面
        if (sf->client_hidden) continue;
        
        // ... 现有边界检查 ...
    }
    return NULL;
}
```

### 4. 合成渲染逻辑

```c
// compositor/compose.c
void mc_surface_foreach_visible(struct mc_server *s, ...) {
    for (int i = 0; i < MC_MAX_SURFACES; i++) {
        struct mc_surface *sf = &s->surfaces[i];
        if (sf->sid == 0) continue;
        if (!sf->visible) continue;  // legacy 标志
        if (sf->client_hidden) continue;  // 新增：客户端隐藏
        if (sf->occluded) continue;       // 新增：被遮挡（优化）
        
        // ... 调用 callback 渲染 ...
    }
}
```

## 使用场景示例

### 场景 1：后台预加载的应用

```c
// 1. 启动时隐藏
mc_surface_t *dashboard = mc_surface_create_shm_ex(
    ctx, 1024, 600, MC_FMT_ARGB8888, MC_ROLE_FULLSCREEN, 2,
    MC_SURF_FLAG_INITIALLY_HIDDEN
);

// 2. 预加载资源（不渲染到屏幕）
load_assets();
render_initial_frame();

// 3. 需要时快速显示
mc_surface_show(dashboard);  // 立即可见，其他 FULLSCREEN 自动隐藏
```

### 场景 2：信息展示 POPUP（输入穿透）

```c
// 状态栏、通知指示器等
mc_surface_t *statusbar = mc_surface_create_shm_ex(
    ctx, 800, 60, MC_FMT_ARGB8888, MC_ROLE_POPUP, 2,
    MC_SURF_FLAG_NO_INPUT  // 可见但不拦截触摸
);

// 触摸事件会穿透到下层 FULLSCREEN
```

### 场景 3：多 FULLSCREEN 切换

```c
// 三个应用都启动
mc_surface_t *app1 = mc_surface_create_shm_ex(..., MC_SURF_FLAG_INITIALLY_HIDDEN);
mc_surface_t *app2 = mc_surface_create_shm_ex(..., MC_SURF_FLAG_INITIALLY_HIDDEN);
mc_surface_t *app3 = mc_surface_create_shm_ex(..., 0);  // 启动时显示

// 切换到 app1
mc_surface_show(app1);  // app3 自动隐藏

// 切换到 app2
mc_surface_show(app2);  // app1 自动隐藏
```

### 场景 4：动态输入控制

```c
// 模态对话框：弹出时禁用下层输入
mc_surface_t *dialog = mc_surface_create_shm_ex(..., MC_ROLE_POPUP, 2, 0);

// 弹出对话框，禁用底层 FULLSCREEN 的输入
mc_surface_set_input_enabled(fullscreen_surf, 0);

// 关闭对话框，恢复输入
mc_surface_destroy(dialog);
mc_surface_set_input_enabled(fullscreen_surf, 1);
```

## 9 种工况验证

| 工况 | 实现方式 | 是否满足 |
|------|---------|---------|
| 1. 后台客户端（FULLSCREEN） | `MC_SURF_FLAG_INITIALLY_HIDDEN` | ✅ |
| 2. 后台弹窗（POPUP） | `MC_SURF_FLAG_INITIALLY_HIDDEN` | ✅ |
| 3. 前台弹窗无焦点不接受事件 | `MC_SURF_FLAG_NO_INPUT` | ✅ |
| 4. 前台弹窗接收事件 | 正常创建 POPUP（默认 `input_enabled=1`） | ✅ |
| 5. 前台 FULLSCREEN | 不带隐藏标志或调用 `mc_surface_show()` | ✅ |
| 6. 后台 FULLSCREEN | `MC_SURF_FLAG_INITIALLY_HIDDEN` | ✅ |
| 7. 切换前后台 FULLSCREEN | `mc_surface_show()` 自动单选 | ✅ |
| 8. FULLSCREEN 上叠加无焦点 POP | POPUP 带 `MC_SURF_FLAG_NO_INPUT` | ✅ |
| 9. POPUP 和 FULLSCREEN 分别接收事件 | hit_test 的 z-order + `input_enabled` 检查 | ✅ |

## 向后兼容性

### 1. 协议兼容
- 新增的 TLV 字段（`MC_T_SURF_FLAGS`）：旧 compositor 忽略未知字段（协议设计保证）
- 新增的消息类型（`CL_SHOW/HIDE/SET_INPUT`）：旧 compositor 返回错误，客户端可降级
- 生命周期事件值 `2` 保持不变：旧客户端仍识别为 HIDDEN

### 2. API 兼容
- `mc_surface_request_focus()` 标记为 deprecated，内部调用 `mc_surface_show()`
- 现有的 `mc_surface_create_shm()` 不受影响（flags=0，默认可见可交互）
- AWTK 的 `lcd_linux_mc_set_hidden()` 保留（内部使用）

### 3. 行为兼容
- 不带新标志的表面行为与现有完全一致
- 遮挡检测逻辑（`is_occluded`）不变
- 输入分发逻辑仅新增额外检查，不影响现有路径

## 测试策略

### 单元测试
1. `mc_surface_show/hide()` 的 FULLSCREEN 单选逻辑
2. `input_enabled` 标志对 hit_test 的影响
3. 生命周期状态计算（client_hidden + occluded 组合）
4. 协议序列化/反序列化

### 集成测试
1. 启动 3 个隐藏 FULLSCREEN，依次 show，验证单选
2. POPUP 带 `NO_INPUT` 标志，验证触摸穿透
3. 运行时调用 `set_input_enabled`，验证动态切换
4. 混合场景：FULLSCREEN + 多个 POPUP（部分穿透）

### 真机验证
1. T507 上运行 AWTK + 2 LVGL 应用，切换前后台
2. 测量启动时隐藏 vs 启动时显示的响应延迟差异
3. 验证 lifecycle 事件日志（区分 BY_USER 和 OCCLUDED）

## 实现步骤

### 阶段 1：核心协议和数据结构（2-3 小时）
1. 扩展 `mc_surface` 结构体（3 个新标志位）
2. 定义协议常量（flags、消息类型、lifecycle 状态）
3. 实现 `mc_surface_show/hide` 的 libmc 端（序列化）

### 阶段 2：compositor 逻辑（3-4 小时）
4. 实现 `CL_SHOW/HIDE/SET_INPUT` 消息处理
5. 修改 `mc_lifecycle_recompute`（区分两种 HIDDEN）
6. 修改 `mc_input_hit_test`（检查 `client_hidden` 和 `input_enabled`）
7. 修改 `mc_surface_foreach_visible`（检查 `client_hidden`）

### 阶段 3：AWTK 封装（1-2 小时）
8. 实现 `lcd_linux_mc_show/hide`
9. 实现 `lcd_linux_mc_set_input_enabled`
10. 处理 lifecycle 事件中的新状态

### 阶段 4：LVGL 封装（1-2 小时）
11. 实现 `lv_port_mc_show/hide`
12. 实现 `lv_port_mc_set_input_enabled`
13. 添加内部状态跟踪

### 阶段 5：测试和文档（2-3 小时）
14. 编写示例程序（9 种工况覆盖）
15. 更新 README.md 和 docs/DESIGN.md
16. 真机验证（T507）

**总计：9-14 小时**

## 风险和缓解

| 风险 | 影响 | 缓解措施 |
|------|------|---------|
| 旧客户端无法使用新功能 | 中 | 协议向后兼容，旧客户端保持原行为 |
| FULLSCREEN 单选逻辑复杂 | 中 | 清晰的状态机，充分的单元测试 |
| lifecycle 事件语义混淆 | 低 | 详细文档 + 明确的枚举命名 |
| input_enabled 与 visible 混淆 | 低 | 清晰的注释 + API 文档 |

## 未来扩展

1. **POPUP 父子关联**：如果未来需要"父应用隐藏时子 POPUP 自动隐藏"，可在协议中添加 `parent_sid` 字段
2. **分组可见性**：支持"应用组"概念，一次 show/hide 多个相关表面
3. **动画过渡**：show/hide 时支持淡入淡出效果（需要 compositor 动画框架）
4. **资源压力策略**：真正实现 SUSPENDED/RESUMED 状态（内存压力时挂起后台应用）

## 附录：数据结构总览

```c
// compositor/surface.h
struct mc_surface {
    uint32_t sid;
    uint32_t cid;
    int      client_slot;
    
    uint16_t w, h;
    uint32_t stride;
    uint8_t  format;
    uint8_t  role;
    int16_t  x, y;
    int      z_order;
    uint32_t focus_stamp;
    
    // 可见性控制（新增）
    uint8_t  client_hidden;   // 客户端主动隐藏
    uint8_t  occluded;        // 被其他表面遮挡
    uint8_t  input_enabled;   // 是否接收输入事件
    
    uint8_t  visible;         // legacy 标志，保持兼容
    uint8_t  flip_y;
    uint8_t  lc_state;        // 当前生命周期状态
    
    // ... 其余字段 ...
};
```

---

**设计完成。** 该设计满足所有 9 种工况，提供清晰的 API 分层（libmc + AWTK + LVGL），保持向后兼容，实现可控且易于测试。
