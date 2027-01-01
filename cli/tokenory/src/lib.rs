// [INPUT]: 组合本地账本引擎的各模块。
// [OUTPUT]: 向 CLI、测试和维护工具导出账本、计价别名、代理、对话、回合、工时和年度回顾接口。IPC 可按订阅周期汇总本机用量。
// [POS]: 内部管理按归档日失效的汇总、按文件复用的历史与实时解析缓存和 macOS 批次内存回收。Rust 引擎的库入口。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
pub mod annual_recap;
pub mod clients;
pub mod collector;
pub mod config;
pub mod db;
pub mod device_snapshot;
pub mod import;
pub mod queries;
pub mod usage;

pub mod pricing;
pub mod cache_savings;
pub mod remote_pricing;
pub mod pricing_aliases;

pub mod ipc;
#[cfg(target_os = "macos")]
mod worker_memory;

pub mod price_coverage;

pub mod price_catalog;

mod conversations;
mod rollout_cache;
mod usage_changes;
pub mod codex_turns;
pub mod codex_subagents;
pub mod antigravity_subagents;
mod claude_subagents;

pub mod turn_analytics;
mod agent_work_time;
mod subscription_usage;

pub mod codex_watch;
