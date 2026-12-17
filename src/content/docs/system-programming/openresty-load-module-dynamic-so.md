---
title: 'OpenResty 动态模块原理：load_module 到底是怎么把 .so 装进 nginx 的'
description: '逐行拆解 nginx/OpenResty 的 load_module 加载链路（dlopen → dlsym → ngx_add_module），讲清动态库 .so 的硬性 ABI 标准，并给出一个从零编译到真实跑通的完整模块示例与 5 类真实报错速查'
pubDate: 2026-12-17
tags: [openresty, nginx, load_module, dynamic-module, lua, c, 系统编程]
---

> 这篇文章里的每一段代码、每一条报错，都是在本机**真编译、真加载、真发请求**跑出来的：nginx 1.31.11 + OpenResty 1.31.9.1（源码构建），示例模块自己写的 `.so`，`nginx -t` 通过、响应头真的加上了、故意写坏的 5 个版本全部拿到了 nginx 的原始报错。
>
> 目标：把 `load_module` 这一个指令，从「写一行配置」讲到「ELF/Mach-O 符号表与 ABI 指纹」这一层。

---

## 一、为什么需要动态模块

nginx 的模块默认是**静态编译**进二进制的：写 C 代码 → `--add-module` → 重新编译整个 nginx → 替换二进制 → 重启。对 OpenResty 生态来说这有两个硬伤：

1. **发布链太长**：一个改配置逻辑的小模块，也要重编整个 nginx（OpenResty 还要带上 LuaJIT）。
2. **和官方二进制不兼容**：你不可能让用户重编 OpenResty 自己的二进制，于是第三方模块（`ngx_devel_kit`、`headers-more`、各类 API 网关/AI 代理模块）只能走动态加载。

`load_module` 就是为此存在的：**不改 nginx 二进制，运行时把一个动态库挂进进程**。它的实现只有几十行，但牵涉的东西比想象中多。

---

## 二、加载链路：一条指令背后的 8 步

### 2.1 指令本身：只能在 main 上下文

`src/core/nginx.c`：

```c
{ ngx_string("load_module"),
  NGX_MAIN_CONF|NGX_DIRECT_CONF|NGX_CONF_TAKE1,
  ngx_load_module,
  0,
  0,
  NULL },
```

`NGX_MAIN_CONF` 决定了它**只能写在 main 段**（`events` / `http` 之外），`NGX_CONF_TAKE1` 表示后面跟一个参数（模块路径）。

### 2.2 加载主流程

`src/core/nginx.c` 的 `ngx_load_module()`（原文）：

```c
static char *
ngx_load_module(ngx_conf_t *cf, ngx_command_t *cmd, void *conf)
{
#if (NGX_HAVE_DLOPEN)
    void                *handle;
    char               **names, **order;
    ngx_str_t           *value, file;
    ngx_uint_t           i;
    ngx_module_t        *module, **modules;
    ngx_pool_cleanup_t  *cln;

    if (cf->cycle->modules_used) {
        return "is specified too late";
    }

    value = cf->args->elts;
    file = value[1];

    if (ngx_conf_full_name(cf->cycle, &file, 0) != NGX_OK) {
        return NGX_CONF_ERROR;
    }

    cln = ngx_pool_cleanup_add(cf->cycle->pool, 0);
    if (cln == NULL) {
        return NGX_CONF_ERROR;
    }

    handle = ngx_dlopen(file.data);
    if (handle == NULL) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           ngx_dlopen_n " \"%s\" failed (%s)",
                           file.data, ngx_dlerror());
        return NGX_CONF_ERROR;
    }

    cln->handler = ngx_unload_module;
    cln->data = handle;

    modules = ngx_dlsym(handle, "ngx_modules");
    if (modules == NULL) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           ngx_dlsym_n " \"%V\", \"%s\" failed (%s)",
                           &value[1], "ngx_modules", ngx_dlerror());
        return NGX_CONF_ERROR;
    }

    names = ngx_dlsym(handle, "ngx_module_names");
    if (names == NULL) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           ngx_dlsym_n " \"%V\", \"%s\" failed (%s)",
                           &value[1], "ngx_module_names", ngx_dlerror());
        return NGX_CONF_ERROR;
    }

    order = ngx_dlsym(handle, "ngx_module_order");

    for (i = 0; modules[i]; i++) {
        module = modules[i];
        module->name = names[i];

        if (ngx_add_module(cf, &file, module, order) != NGX_OK) {
            return NGX_CONF_ERROR;
        }

        ngx_log_debug2(NGX_LOG_DEBUG_CORE, cf->log, 0, "module: %s i:%ui",
                       module->name, module->index);
    }

    return NGX_CONF_OK;
```

拆成流程图：

```mermaid
flowchart TD
    A["nginx 启动<br/>解析 nginx.conf"] --> B["遇到 load_module<br/>main 上下文指令"]
    B --> C{"cycle->modules_used<br/>是否已用过模块"}
    C -->|"是"| C1["报错 is specified too late"]
    C -->|"否"| D["ngx_conf_full_name<br/>相对路径展开为绝对路径"]
    D --> E["ngx_pool_cleanup_add<br/>登记退出时的 dlclose 回调"]
    E --> F["ngx_dlopen<br/>dlopen 加 RTLD_NOW 与 RTLD_GLOBAL"]
    F --> G["dlsym 取 ngx_modules 数组"]
    G --> H["dlsym 取 ngx_module_names 数组"]
    H --> I["dlsym 取 ngx_module_order<br/>可选 缺省不报错"]
    I --> J["ngx_add_module<br/>校验 version 与 signature"]
    J --> K["写入 cycle->modules 数组<br/>分配模块 index"]
```

### 2.3 三个容易忽略的细节

**① `dlopen` 的旗标决定了失败时机。** `src/os/unix/ngx_dlopen.h`：

```c
#define ngx_dlopen(path)           dlopen((char *) path, RTLD_NOW | RTLD_GLOBAL)
```

- `RTLD_NOW`：**所有**符号在 `dlopen` 那一刻就解析完。模块里任何一个 `ngx_*` 符号在 nginx 主程序里找不到，**加载当场失败**，而不是等到第一次调用才崩。
- `RTLD_GLOBAL`：把动态库里的符号放进全局符号表，模块之间可以互相引用。

**② 模块名不是模块自己写的，是 nginx 从 `ngx_module_names[]` 里覆盖的。** 注意上面那行 `module->name = names[i];` —— nginx 用 names 数组逐项覆盖 `ngx_module_t.name`。所以**两个数组必须严格一一对应**（个数、顺序）。

**③ 卸载是注册在内存池上的 cleanup。** `cln->handler = ngx_unload_module` —— 进程退出时 nginx 会 `dlclose` 掉这个动态库。这也是为什么 `load_module` 只能写在 main 段：模块必须在配置解析阶段就装好。

### 2.4 装进去之后还要过三道闸

`src/core/ngx_module.c` 的 `ngx_add_module()`（节选）：

```c
    if (module->version != nginx_version) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "module \"%V\" version %ui instead of %ui",
                           file, module->version, (ngx_uint_t) nginx_version);
        return NGX_ERROR;
    }

    if (ngx_strcmp(module->signature, NGX_MODULE_SIGNATURE) != 0) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "module \"%V\" is not binary compatible",
                           file);
        return NGX_ERROR;
    }

    for (m = 0; cf->cycle->modules[m]; m++) {
        if (ngx_strcmp(cf->cycle->modules[m]->name, module->name) == 0) {
            ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                               "module \"%s\" is already loaded",
                               module->name);
            return NGX_ERROR;
        }
    }
```

**版本号**要严格等于 `nginx_version`；**签名**要逐字节等于 `NGX_MODULE_SIGNATURE`；**模块名**不能和已加载的重复。

---

## 三、动态库的硬性标准（.so 到底要长什么样）

### 3.1 必须导出两个符号数组

这是**最常被漏掉**的一条。nginx 会 `dlsym` 三个符号，前两个是**强制**的：

| 符号 | 是否必需 | 作用 |
|:--|:--:|:--|
| `ngx_modules[]` | ✅ 必需 | `ngx_module_t*` 数组，以 `NULL` 结尾 |
| `ngx_module_names[]` | ✅ 必需 | 模块名字符串数组，与上面一一对应 |
| `ngx_module_order[]` | 可选 | 控制模块之间的执行顺序 |

官方 `auto/modules` 里生成这两个数组的模板（nginx 自己就是这么生成的）：

```sh
echo 'ngx_module_t *ngx_modules[] = {'        >> $NGX_MODULES_C
for mod in $modules
do
    echo "    &$mod,"                         >> $NGX_MODULES_C
done
cat << END                                    >> $NGX_MODULES_C
    NULL
};

END

echo 'char *ngx_module_names[] = {'           >> $NGX_MODULES_C

for mod in $modules
do
    echo "    \"$mod\","                      >> $NGX_MODULES_C
done
```

> 注意：你的 `.so` 里导出 `ngx_modules` 这个符号，和 nginx 主程序里的同名符号**冲突是正常的**。`dlsym(handle, ...)` 优先在 handle 自己的符号表里查找，所以拿到的是你这个动态库的。

### 3.2 `ngx_module_t` 结构体就是 ABI 契约

`src/core/ngx_module.h`：

```c
struct ngx_module_s {
    ngx_uint_t            ctx_index;
    ngx_uint_t            index;

    char                 *name;

    ngx_uint_t            spare0;
    ngx_uint_t            spare1;

    ngx_uint_t            version;
    const char           *signature;

    void                 *ctx;
    ngx_command_t        *commands;
    ngx_uint_t            type;

    ngx_int_t           (*init_master)(ngx_log_t *log);
    ngx_int_t           (*init_module)(ngx_cycle_t *cycle);
    ngx_int_t           (*init_process)(ngx_cycle_t *cycle);
    ngx_int_t           (*init_thread)(ngx_cycle_t *cycle);
    void                (*exit_thread)(ngx_cycle_t *cycle);
    void                (*exit_process)(ngx_cycle_t *cycle);
    void                (*exit_master)(ngx_cycle_t *cycle);

    uintptr_t             spare_hook0;
    ...
    uintptr_t             spare_hook7;
};
```

初始化用官方宏，别手写：

```c
#define NGX_MODULE_V1                                                         \
    NGX_MODULE_UNSET_INDEX, NGX_MODULE_UNSET_INDEX,                           \
    NULL, 0, 0, nginx_version, NGX_MODULE_SIGNATURE

#define NGX_MODULE_V1_PADDING  0, 0, 0, 0, 0, 0, 0, 0
```

`NGX_MODULE_V1` 一次填好了 `ctx_index / index / name / spare0 / spare1 / version / signature` 七个字段 —— 其中 `version` 直接取 `nginx_version`，`signature` 直接取 `NGX_MODULE_SIGNATURE`。**这就是为什么模块必须和目标 nginx 用同一份头文件编译。**

### 3.3 签名是一条 35 段的"编译期指纹"

现代 nginx 的签名不再是老版本的固定串，而是把**编译期的所有特性开关**都编进去（`src/core/ngx_module.h`，节选）：

```c
#define NGX_MODULE_SIGNATURE_0                                                \
    ngx_value(NGX_PTR_SIZE) ","                                               \
    ngx_value(NGX_SIG_ATOMIC_T_SIZE) ","                                      \
    ngx_value(NGX_TIME_T_SIZE) ","

#if (NGX_HAVE_KQUEUE)
#define NGX_MODULE_SIGNATURE_1   "1"
#else
#define NGX_MODULE_SIGNATURE_1   "0"
#endif
...
#if (NGX_HAVE_EPOLL)
#define NGX_MODULE_SIGNATURE_6   "1"
...
#if (NGX_PCRE)
#define NGX_MODULE_SIGNATURE_23  "1"
...
#if (NGX_HTTP_SSL || NGX_COMPAT)
#define NGX_MODULE_SIGNATURE_24  "1"
...
#if (NGX_QUIC || NGX_COMPAT)
#define NGX_MODULE_SIGNATURE_18  "1"
...
#define NGX_MODULE_SIGNATURE                                                  \
    NGX_MODULE_SIGNATURE_0 NGX_MODULE_SIGNATURE_1 NGX_MODULE_SIGNATURE_2      \
    ... （一直到 NGX_MODULE_SIGNATURE_34）
```

也就是说，签名里编进了：指针宽度、`atomic_t` 大小、`time_t` 大小、epoll/kqueue、file aio、sendfile、eventfd、keepalive tunable、IPv6、deferred accept、setfib、TCP fastopen、Unix domain、variadic macros、**QUIC**、openat、atomic ops、POSIX sem、**线程**、**PCRE**、**SSL**、gzip、**X-Forwarded-For**、**realip**、**headers**、DAV、cache、upstream zone、**compat 模式**……

**结论（很重要）**：模块必须用**与目标 nginx 完全一致的 configure 选项、编译器、平台**去编译。只要目标 nginx 编译时开了 SSL 而你没开（或反过来），签名就不同 → `is not binary compatible`。

> 实践含义：**不要用发行版预编译的 nginx 头文件去构建模块**，要用和目标二进制同源的源码树（`objs/ngx_auto_config.h` 就在 `objs/` 目录里）。

### 3.4 自检：符号表里必须能看到那三个符号

```bash
# macOS
nm -gU ngx_http_demo_module.so | grep -E "ngx_modules|ngx_module_names"

# Linux
readelf -Ws ngx_http_demo_module.so | grep -E "ngx_modules|ngx_module_names"
```

本机实测输出：

```
0000000000002108 D _ngx_http_demo_module
00000000000021e0 D _ngx_module_names
00000000000021d0 D _ngx_modules
```

---

## 四、完整示例：写一个能跑的动态模块

### 4.1 模块源码

这个模块给响应加一个 `X-Demo-Module` 头，并提供 `demo_header on|off;` 与 `demo_tag <str>;` 两个指令（可写在 main/server/location 三级）：

```c
/*
 * ngx_http_demo_module.c — 最小但完整的 nginx/OpenResty 动态模块
 */
#include <ngx_config.h>
#include <ngx_core.h>
#include <ngx_http.h>

typedef struct {
    ngx_flag_t   enable;      /* demo_header on|off; */
    ngx_str_t    tag;         /* 响应头里带的标识 */
} ngx_http_demo_loc_conf_t;

static ngx_http_output_header_filter_pt  ngx_http_demo_next_header_filter;

/* 前置声明：下面要用它取 loc_conf */
extern ngx_module_t  ngx_http_demo_module;

static void *ngx_http_demo_create_loc_conf(ngx_conf_t *cf);
static char *ngx_http_demo_merge_loc_conf(ngx_conf_t *cf, void *parent, void *child);
static ngx_int_t ngx_http_demo_postconfiguration(ngx_conf_t *cf);
static ngx_int_t ngx_http_demo_header_filter(ngx_http_request_t *r);

static ngx_command_t  ngx_http_demo_commands[] = {

    { ngx_string("demo_header"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_FLAG,
      ngx_conf_set_flag_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_demo_loc_conf_t, enable),
      NULL },

    { ngx_string("demo_tag"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_TAKE1,
      ngx_conf_set_str_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_demo_loc_conf_t, tag),
      NULL },

      ngx_null_command
};

/* ngx_http_module_t 一共 8 个字段，顺序不能错 */
static ngx_http_module_t  ngx_http_demo_module_ctx = {
    NULL,                                        /* preconfiguration */
    ngx_http_demo_postconfiguration,             /* postconfiguration */
    NULL,                                        /* create main conf */
    NULL,                                        /* init main conf */
    NULL,                                        /* create srv conf */
    NULL,                                        /* merge srv conf */
    ngx_http_demo_create_loc_conf,               /* create loc conf */
    ngx_http_demo_merge_loc_conf                 /* merge loc conf */
};

static void *
ngx_http_demo_create_loc_conf(ngx_conf_t *cf)
{
    ngx_http_demo_loc_conf_t  *conf;

    conf = ngx_pcalloc(cf->pool, sizeof(ngx_http_demo_loc_conf_t));
    if (conf == NULL) {
        return NULL;
    }

    /*
     * ⚠️ 字符串型指令这里绝不能预填默认值！
     * ngx_conf_set_str_slot() 的判定是「if (field->data) return "is duplicate"」，
     * 一旦这里给了默认值，用户写 demo_tag xxx; 就会直接报
     *     "demo_tag" directive is duplicate
     * 正确做法：这里留空（data == NULL），默认值在 merge_loc_conf 里兜底。
     */
    conf->enable = NGX_CONF_UNSET;

    return conf;
}

static char *
ngx_http_demo_merge_loc_conf(ngx_conf_t *cf, void *parent, void *child)
{
    ngx_http_demo_loc_conf_t  *prev = parent;
    ngx_http_demo_loc_conf_t  *conf = child;

    ngx_conf_merge_value(conf->enable, prev->enable, 0);
    ngx_conf_merge_str_value(conf->tag, prev->tag, "nginx-dynamic-module");

    return NGX_CONF_OK;
}

static ngx_int_t
ngx_http_demo_postconfiguration(ngx_conf_t *cf)
{
    /* 经典链式注册：把自己挂到链头，并保存原来的链头 */
    ngx_http_demo_next_header_filter = ngx_http_top_header_filter;
    ngx_http_top_header_filter = ngx_http_demo_header_filter;

    return NGX_OK;
}

static ngx_int_t
ngx_http_demo_header_filter(ngx_http_request_t *r)
{
    ngx_http_demo_loc_conf_t  *conf;
    ngx_table_elt_t            *h;

    if (r != r->main) {
        return ngx_http_demo_next_header_filter(r);
    }

    conf = ngx_http_get_module_loc_conf(r, ngx_http_demo_module);
    if (conf == NULL || !conf->enable) {
        return ngx_http_demo_next_header_filter(r);
    }

    h = ngx_list_push(&r->headers_out.headers);
    if (h == NULL) {
        return NGX_ERROR;
    }

    h->hash = 1;
    ngx_str_set(&h->key, "X-Demo-Module");
    h->value = conf->tag;

    return ngx_http_demo_next_header_filter(r);
}

ngx_module_t  ngx_http_demo_module = {
    NGX_MODULE_V1,
    &ngx_http_demo_module_ctx,
    ngx_http_demo_commands,
    NGX_HTTP_MODULE,
    NULL, NULL, NULL, NULL, NULL, NULL, NULL,
    NGX_MODULE_V1_PADDING
};

/* ↓ 动态模块的硬性要求：前两个符号必须导出，且与 names 一一对应 ↓ */
ngx_module_t  *ngx_modules[] = {
    &ngx_http_demo_module,
    NULL
};

char  *ngx_module_names[] = {
    "ngx_http_demo_module",
    NULL
};
```

### 4.2 编译

include 路径必须来自**目标 nginx 自己的源码树**（`objs/` 里是 configure 生成的 `ngx_auto_config.h`）：

```bash
SRC=/path/to/nginx-1.31.11

INCS=""
for d in objs src/core src/event src/event/modules src/event/quic src/os/unix src/http src/http/modules; do
  INCS="$INCS -I $SRC/$d"
done

# 从 nginx 自己的 Makefile 里取 CFLAGS
CFLAGS=$(sed -n 's/^CFLAGS = //p' $SRC/objs/Makefile | head -1)

cc -fPIC -c -o objs/ngx_http_demo_module.o ngx_http_demo_module.c \
   -I $SRC/objs $INCS $CFLAGS

# 链接成动态库
#   Linux:   cc -shared -o ngx_http_demo_module.so objs/ngx_http_demo_module.o
#   macOS:   cc -bundle -undefined dynamic_lookup -o ngx_http_demo_module.so objs/ngx_http_demo_module.o
```

两个平台的关键差异：

| | Linux | macOS |
|:--|:--|:--|
| 动态库类型 | `.so`（ELF shared object）| `.bundle` / `.dylib`（Mach-O bundle）|
| 链接参数 | `-shared` | `-bundle -undefined dynamic_lookup` |
| 链接期允许未定义符号 | 默认允许 | **必须**显式 `-undefined dynamic_lookup` |
| 模块里 `ngx_*` 符号从哪来 | nginx 主程序导出（`-rdynamic`/`-Wl,-E`）| 主程序的全局命名空间 |

> macOS 上少了 `-undefined dynamic_lookup` 会直接链接失败（`undefined symbol _ngx_palloc` 等）。

### 4.3 使用

```nginx
load_module /usr/local/nginx/modules/ngx_http_demo_module.so;

events { worker_connections 1024; }

http {
    server {
        listen 80;

        # server 级：开启 + 指定标识
        demo_header on;
        demo_tag "loaded-via-load_module";

        location / {
            root /var/www/html;
        }

        # location 级：覆盖关闭
        location /off {
            demo_header off;
        }
    }
}
```

### 4.4 实测结果

配置检查：

```
$ nginx -t
nginx: the configuration file .../nginx.conf syntax is ok
nginx: configuration file .../nginx.conf test is successful
```

真实请求（本机 nginx 1.31.11，macOS）：

```
$ curl -D - http://127.0.0.1:18099/
HTTP/1.1 200 OK
X-Demo-Module: loaded-via-load_module
hello from nginx

$ curl -D - http://127.0.0.1:18099/off
HTTP/1.1 200 OK
header disabled            ← 没有 X-Demo-Module，location 级覆盖生效
```

同一个模块源码，用 **OpenResty 1.31.9.1 的源码树重新编译**（同一份代码，换源码树）后加载到 OpenResty 二进制，同样生效：

```
$ curl -D - http://127.0.0.1:18099/
HTTP/1.1 200 OK
Server: openresty/1.31.9.1
X-Demo-Module: loaded-via-load_module
hello from nginx

$ curl -D - http://127.0.0.1:18099/off
HTTP/1.1 200 OK
Server: openresty/1.31.9.1
header disabled
```

**模块在 HTTP 响应里留下的痕迹已被真实观测到** —— nginx 与 OpenResty 两个二进制都验过。

### 4.5 四个我真踩过的坑

| 坑 | 现象 | 根因 | 正解 |
|:--|:--|:--|:--|
| `ngx_http_module_t` 字段数写错 | `incompatible function pointer types` + `missing field 'create_srv_conf' initializer` | 现代 nginx 的 ctx 是 **8 个字段**（pre/post + main×2 + srv×2 + loc×2），不是 4 个 | 按 8 字段顺序填 |
| `conf->tag = ngx_string("x")` | `expected expression` | `ngx_string()` 是复合字面量，不能直接赋给结构体字段 | 用 `ngx_str_set(&conf->tag, "x")`，且**别在 create 阶段设默认值** |
| 在 create 阶段给字符串指令预填默认值 | `"demo_tag" directive is duplicate` | `ngx_conf_set_str_slot()` 判 `if (field->data) return "is duplicate"` | 默认值放 `merge_loc_conf`，用 `ngx_conf_merge_str_value()` |
| 用 `phases[NGX_HTTP_HEADER_FILTER_PHASE].handlers.unshift` | `use of undeclared identifier 'NGX_HTTP_HEADER_FILTER_PHASE'` | 现代 nginx 没有这个 phase，header filter 是**链式**的 | `ngx_http_top_header_filter = my_filter;`（并保存原链头）|

---

## 五、报错速查表（全部为本机实测原文）

把模块故意写坏，nginx 的原始报错如下——**照着报错反推原因，比背规则快得多**：

| 场景 | nginx 真实报错 | 原因与修法 |
|:--|:--|:--|
| 签名对不上 | `module "/path/bad_sig.so" is not binary compatible` | 编译期特性开关与目标 nginx 不一致 → 用同源源码树 + 同样的 configure 选项重编 |
| 版本号对不上 | `module "/path/bad_ver.so" version 99999 instead of 1031011` | `ngx_module_t.version` 必须等于目标二进制的 `nginx_version` |
| **跨二进制复用（真实踩到）** | `module "/.../ngx_http_demo_module.so" version 1031011 instead of 1031009` | 用 nginx 1.31.11 的源码树编出来的 `.so`，丢给 OpenResty 1.31.9.1 加载 → 两个二进制 core 版本不同。**同一份 C 源码必须针对目标二进制的源码树重编** |
| 少导出 `ngx_module_names` | `dlsym() "/path/no_names.so", "ngx_module_names" failed (dlsym(0x..., ngx_module_names): symbol not found)` | 两个数组必须都导出 |
| `load_module` 写晚了 | `"load_module" directive is specified too late` | 必须在 main 段，且在任何用模块的指令之前 |
| 文件不存在 | `dlopen() "/path/nonexistent.so" failed (dlopen(..., 0x000A): tried: '...' (no such file), ...)` | 路径相对 prefix 展开，先确认绝对路径 |
| 模块名重复 | `module "xxx" is already loaded` | 同一个模块被 load 两次 |
| 模块数量超限 | `too many modules loaded` | 超过 `ngx_max_module`（动态模块默认上限 128）|

> 版本号那一行里的 `1031011` 就是 nginx 1.31.11 的 `nginx_version` 编码（`1*10000 + 31*100 + 11`），一眼就能看出该模块是给哪个版本编的。

---

## 六、OpenResty 的特殊性

OpenResty = nginx + LuaJIT + `ngx_lua`。**`load_module` 走的是完全相同的 nginx core 路径**（OpenResty 的 `src/core/nginx.c` 与 nginx 一致），所以本文第二、三、四节的规则**逐字适用于 OpenResty**。但 OpenResty 生态里还有三种完全不同的"加载"，容易混：

| 机制 | 加载的是什么 | 何时生效 | 典型场景 |
|:--|:--|:--|:--|
| `load_module` | nginx C 模块（`.so` / `.bundle`）| **启动时**，main 段 | 补 C 语言能力：`ngx_devel_kit`、`headers-more`、各类网关/代理模块 |
| `lua_package_cpath` | **Lua** C 扩展（`.so`，LuaJIT ABI）| 运行时，`require` 时 | Lua 里调 C：`lua-resty-*` 系列、`cjson`、`ffi` 绑定 |
| LuaJIT `ffi` | 任意 C 函数 | 运行时，调用时 | **不写 nginx 模块**就能调 C 库（但无法注册 nginx 指令/挂 filter 链）|

**关键区分**：`load_module` 加载的 `.so` 必须遵守本文第三、四节的 ABI 契约；而 `lua_package_cpath` 加载的 `.so` 遵守的是 **LuaJIT 的 C API ABI**，两者的符号要求完全不同，把它们混在一起编译是最常见的错误来源。

补充两点 OpenResty 特有的实践：

1. **`--with-compat`**：OpenResty 默认开启，它会把签名里的兼容位（`NGX_COMPAT` → `NGX_MODULE_SIGNATURE_34`）置 1，让按"兼容模式"编译的第三方模块能加载进来。这是第三方模块作者必须知道的开关。
2. **OpenResty 内置的 `ngx_lua` 是静态链接的**，不需要 `load_module`；想加 Lua 能力用 `opm` / `luarocks` 装到 `lua_package_path`，想加 C 能力才需要 `load_module`。

---

## 七、运维清单

把 `.so` 交付出去时，这几件事比代码本身更容易出事：

1. **必须与目标二进制同源编译**：把 nginx/OpenResty 的源码版本、configure 参数、编译器一起交付（或直接交付编译好的 `.so` + 校验值）。
2. **`nginx -t` 是唯一的快速验证**：它会走完 dlopen → dlsym → ABI 校验的全流程，报错信息比运行时崩溃友好得多。
3. **加载时机 = 进程启动**：`load_module` 不能热加载。改了 `.so` 要 **restart 而不是 reload**（reload 只会重读配置，不会重新 dlopen）。
4. **相对路径按 prefix 展开**：`load_module modules/xxx.so;` 会被展开为 `<prefix>/modules/xxx.so`，容器里挂载路径要和 prefix 对得上。
5. **符号自检**：`nm -gU` / `readelf -Ws` 确认 `ngx_modules`、`ngx_module_names` 都在，再上机器。
6. **依赖库**：`ldd xxx.so` 看有没有缺的系统库；OpenResty 场景还要注意 LuaJIT/OpenSSL 的版本匹配。

---

## 参考

- nginx 源码：`src/core/nginx.c`（`ngx_load_module`）、`src/core/ngx_module.c`（`ngx_add_module`）、`src/core/ngx_module.h`（`NGX_MODULE_V1` / `NGX_MODULE_SIGNATURE` / `ngx_module_t`）、`src/os/unix/ngx_dlopen.h`（`RTLD_NOW | RTLD_GLOBAL`）、`auto/modules`（`ngx_modules` / `ngx_module_names` 生成模板）
- 本文实测环境：nginx 1.31.11、OpenResty 1.31.9.1、macOS (Apple clang 17)、示例模块源码见文中
- 相关：OpenResty 官方文档「Dynamic Modules」章节
