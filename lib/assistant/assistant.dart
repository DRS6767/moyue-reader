/// AI 助手 · 对外唯一 barrel
///
/// 旧代码**只**需要 import 这一个文件来初始化/打开助手。内部目录结构对外隐藏。
library;

export 'config/free_sources.dart';
export 'config/profile.dart';
export 'config/profile_store.dart';
export 'config/ui_prefs.dart';
export 'config/writing_presets.dart';
export 'core/agent.dart';
export 'core/llm_fc.dart';
export 'core/session.dart';
export 'core/session_store.dart';
export 'core/session_transfer.dart';
export 'search/zlib_account.dart';
export 'search/zlib_eapi.dart';
export 'search/web_search.dart';
export 'bridge/app_bridge.dart';
export 'bridge/reader_bridge.dart';
export 'bridge/reader_ops.dart';
export 'ui/chat_page.dart';
export 'ui/render/markdown_view.dart';
export 'ui/render/mermaid_block.dart';
export 'ui/voice/assistant_voice.dart';
export 'ui/settings_page.dart';
