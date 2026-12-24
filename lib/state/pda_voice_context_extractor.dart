import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Deterministic L0/L1 technical context sidecar extracted for STT biasing
/// (ADR 0013).
@immutable
final class VoiceSttContextSidecar {
  const VoiceSttContextSidecar({
    required this.workspaceName,
    required this.terms,
    required this.corpusText,
  });

  static const VoiceSttContextSidecar empty = VoiceSttContextSidecar(
    workspaceName: '',
    terms: <String>[],
    corpusText: '',
  );

  final String workspaceName;
  final List<String> terms;
  final String corpusText;

  bool get isEmpty => corpusText.isEmpty;
}

/// Deterministic `< 1 ms` L0/L1 technical context extractor for BYOK STT
/// corpus biasing.
///
/// Extracts ONLY technical identifiers:
/// - Workspace basename
/// - Backtick-quoted technical code tokens / filenames
/// - `camelCase` / `PascalCase` identifiers
/// - `snake_case` / `kebab-case` identifiers and file names with extensions
/// - Uppercase technical acronyms (e.g. `ACP`, `PCM16`, `BYOK`, `WSS`, `FFI`)
/// - Capitalized single-word technical proper nouns (curated dev-ecosystem
///   allowlist + Latin proper nouns embedded in CJK/mixed-language prose,
///   excluding common English prose/sentence-starter stopwords)
///
/// Strictly excludes natural-language prose, private personal slang, emails,
/// URLs, IP addresses, and secret/token-shaped strings.
final class PdaVoiceContextExtractor {
  const PdaVoiceContextExtractor._();

  static const int maxTurns = 6;
  static const int maxTerms = 30;
  static const int maxCorpusChars = 196;

  static final RegExp _backtickPattern = RegExp(r'`([^`\r\n]{2,48})`');
  static final RegExp _camelPascalPattern = RegExp(
    r'\b(?:[a-z]+[A-Z][A-Za-z0-9]*|[A-Z][a-z]+[A-Z][A-Za-z0-9]*|[A-Z]{2,6}[a-z]+[A-Za-z0-9]*)\b',
  );
  static final RegExp _snakeKebabFilePattern = RegExp(
    r'\b[A-Za-z][A-Za-z0-9]*(?:[_-][A-Za-z0-9]+)+(?:\.[A-Za-z0-9]{1,8})?\b|\b[A-Za-z][A-Za-z0-9_-]{1,32}\.(?:dart|kt|rs|ts|tsx|js|py|go|json|yaml|yml|xml|md|sh|so|m4a|wav|gradle|kts|toml|sql)\b',
  );
  static final RegExp _acronymPattern = RegExp(r'\b[A-Z]{2,10}[0-9]{0,2}\b');
  static final RegExp _capitalizedWordPattern = RegExp(
    r'(?<![A-Za-z0-9_])[A-Z][a-z]{2,23}(?:[0-9]{1,2})?(?![A-Za-z0-9_])',
  );
  static final RegExp _cjkPattern = RegExp(
    r'[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]',
  );
  static final RegExp _trailingDigitsPattern = RegExp(r'[0-9]{1,2}$');

  static final RegExp _emailPattern = RegExp(
    r'[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}',
  );
  static final RegExp _urlPattern = RegExp(
    r'(?:https?|wss?)://\S+',
    caseSensitive: false,
  );
  static final RegExp _inlineSecretPattern = RegExp(
    r'(?<![A-Za-z0-9_-])(?:sk|pk|pgt|ghp|gho|ghs|ghu|github_pat|glpat|xoxb|xoxp|xoxa|xoxr|AIza|AKIA|ASIA)(?:[_-][A-Za-z0-9_-]{6,}|[A-Za-z0-9_-]{12,})(?![A-Za-z0-9_-])|\bBearer\s+[A-Za-z0-9._~+/=-]{6,}',
    caseSensitive: false,
  );

  static final RegExp _singleTechTokenPattern = RegExp(
    r'^[A-Za-z0-9_./:-]{2,48}$',
  );
  static final RegExp _secretPrefixPattern = RegExp(
    r'^(?:sk|pk|pgt|ghp|gho|ghs|ghu|github_pat|glpat|xoxb|xoxp|xoxa|xoxr|AIza|AKIA|ASIA)(?:[_-][A-Za-z0-9_-]{6,}|[A-Za-z0-9_-]{12,})$',
    caseSensitive: false,
  );
  static final RegExp _longHexOrTokenPattern = RegExp(r'^[A-Fa-f0-9]{20,}$');
  static final RegExp _ipv4Pattern = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');

  static const Set<String> _stopAcronyms = <String>{
    'OK',
    'NO',
    'YES',
    'AM',
    'PM',
    'US',
    'UK',
    'EU',
    'CN',
    'ID',
    'OR',
    'AND',
    'THE',
    'FOR',
    'NOT',
    'ALL',
    'NEW',
    'GET',
    'SET',
    'ADD',
    'RUN',
    'TODO',
    'NOTE',
    'LOL',
    'OMG',
    'FYI',
    'ASAP',
  };

  /// Curated vendor-neutral set of single-word capitalized technical proper
  /// nouns frequently used in software engineering and mobile workflows.
  static const Set<String> _knownTechProperNouns = <String>{
    'flutter',
    'ubuntu',
    'android',
    'kotlin',
    'python',
    'docker',
    'gradle',
    'rust',
    'linux',
    'windows',
    'swift',
    'react',
    'github',
    'gitlab',
    'tailscale',
    'polyglot',
    'dashscope',
    'gemini',
    'claude',
    'grok',
    'openai',
    'anthropic',
    'qwen',
    'deepseek',
    'llama',
    'mistral',
    'dart',
    'java',
    'golang',
    'typescript',
    'javascript',
    'nodejs',
    'nextjs',
    'svelte',
    'angular',
    'vue',
    'webpack',
    'vite',
    'esbuild',
    'cargo',
    'maven',
    'cmake',
    'ninja',
    'clang',
    'llvm',
    'bazel',
    'proot',
    'termux',
    'debian',
    'alpine',
    'fedora',
    'macos',
    'xcode',
    'firebase',
    'supabase',
    'postgres',
    'postgresql',
    'sqlite',
    'redis',
    'mongodb',
    'mysql',
    'kafka',
    'nginx',
    'caddy',
    'envoy',
    'kubernetes',
    'terraform',
    'opentofu',
    'ansible',
    'prometheus',
    'grafana',
    'sentry',
    'cloudflare',
    'vercel',
    'netlify',
    'whisper',
    'ffmpeg',
    'webrtc',
    'protobuf',
    'graphql',
    'grpc',
    'oauth',
    'mermaid',
    'markdown',
    'copilot',
    'cursor',
    'antigravity',
    'codex',
    'emulator',
    'scrcpy',
    'frida',
    'webview',
    'material',
    'cupertino',
    'skia',
    'impeller',
    'riverpod',
    'provider',
    'mockito',
    'junit',
    'pytest',
    'playwright',
    'cypress',
    'selenium',
    'figma',
    'linear',
    'notion',
    'slack',
    'discord',
    'telegram',
    'obsidian',
    'vscode',
    'neovim',
    'tmux',
    'powershell',
    'alacritty',
    'ghostty',
    'wezterm',
    'homebrew',
    'dpkg',
    'systemd',
    'wireguard',
    'zerotier',
    'openssh',
    'openssl',
    'chromium',
    'firefox',
    'safari',
    'webkit',
    'vulkan',
    'opengl',
    'metal',
    'cuda',
    'pytorch',
    'tensorflow',
    'numpy',
    'pandas',
    'fastapi',
    'django',
    'flask',
    'spring',
    'express',
    'prisma',
    'drizzle',
    'tailwind',
  };

  /// Common English sentence starters and general prose words excluded from
  /// capitalized single-word extraction.
  static const Set<String> _stopProseWords = <String>{
    'the',
    'this',
    'that',
    'these',
    'those',
    'when',
    'what',
    'where',
    'which',
    'while',
    'who',
    'whom',
    'whose',
    'why',
    'how',
    'hello',
    'hey',
    'please',
    'thanks',
    'thank',
    'sorry',
    'also',
    'just',
    'yes',
    'not',
    'but',
    'and',
    'for',
    'with',
    'from',
    'into',
    'onto',
    'about',
    'after',
    'before',
    'under',
    'over',
    'between',
    'through',
    'during',
    'without',
    'within',
    'here',
    'there',
    'then',
    'now',
    'today',
    'tomorrow',
    'yesterday',
    'maybe',
    'perhaps',
    'sure',
    'okay',
    'great',
    'good',
    'nice',
    'fine',
    'done',
    'next',
    'first',
    'second',
    'third',
    'last',
    'final',
    'some',
    'many',
    'more',
    'most',
    'very',
    'much',
    'only',
    'even',
    'still',
    'well',
    'already',
    'always',
    'never',
    'often',
    'sometimes',
    'usually',
    'because',
    'since',
    'although',
    'though',
    'however',
    'therefore',
    'instead',
    'otherwise',
    'meanwhile',
    'should',
    'could',
    'would',
    'might',
    'must',
    'will',
    'shall',
    'have',
    'has',
    'had',
    'does',
    'did',
    'are',
    'was',
    'were',
    'been',
    'being',
    'make',
    'made',
    'take',
    'took',
    'give',
    'gave',
    'keep',
    'kept',
    'let',
    'try',
    'use',
    'using',
    'used',
    'need',
    'want',
    'think',
    'know',
    'look',
    'see',
    'check',
    'help',
    'start',
    'stop',
    'open',
    'close',
    'show',
    'hide',
    'run',
    'running',
    'build',
    'built',
    'test',
    'testing',
    'note',
    'warning',
    'error',
    'info',
    'update',
    'updated',
    'fixed',
    'added',
    'removed',
    'changed',
    'summary',
    'result',
    'results',
    'details',
    'example',
    'examples',
    'turn',
    'step',
    'steps',
    'mode',
    'room',
    'studio',
    'contact',
    'rotate',
    'visit',
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
    'january',
    'february',
    'march',
    'april',
    'may',
    'june',
    'july',
    'august',
    'september',
    'october',
    'november',
    'december',
    'english',
    'chinese',
    'japanese',
    'korean',
    'actually',
    'really',
    'basically',
    'anyway',
    'wait',
    'everyone',
    'someone',
    'anyone',
    'nobody',
    'nothing',
    'something',
    'everything',
    'morning',
    'afternoon',
    'evening',
    'night',
    'bearer',
    'token',
    'secret',
    'password',
    'alice',
    'bob',
    'charlie',
    'david',
    'john',
    'jane',
    'michael',
    'sarah',
    'james',
    'robert',
    'william',
    'richard',
    'thomas',
    'daniel',
    'matthew',
    'anthony',
    'andrew',
    'kevin',
    'brian',
    'jason',
    'ryan',
    'eric',
    'alex',
    'chris',
    'peter',
    'paul',
    'mark',
    'luke',
    'emily',
    'emma',
    'olivia',
    'sophia',
    'chloe',
    'grace',
    'hannah',
    'jessica',
    'rachel',
    'laura',
    'anna',
    'mary',
    'lisa',
    'linda',
    'karen',
    'nancy',
    'susan',
    'helen',
    'amy',
    'claire',
    'lily',
    'lucas',
    'ethan',
    'noah',
    'liam',
    'leo',
    'max',
    'sam',
    'ben',
    'tom',
    'jack',
    'henry',
    'frank',
    'george',
    'steve',
    'mike',
    'nick',
    'tony',
  };

  /// Extracts a privacy-safe technical [VoiceSttContextSidecar] from
  /// [workspacePath] and the latest turns in [recentTurnTexts].
  static VoiceSttContextSidecar extract({
    String? workspacePath,
    required List<String> recentTurnTexts,
    int maxTurnCount = maxTurns,
    int maxTermCount = maxTerms,
    int maxChars = maxCorpusChars,
  }) {
    final cleanWorkspace = _sanitizeWorkspaceName(workspacePath);
    final startIdx = recentTurnTexts.length > maxTurnCount
        ? recentTurnTexts.length - maxTurnCount
        : 0;
    final window = recentTurnTexts.sublist(startIdx);

    final scores = <String, int>{};
    final canonicalForm = <String, String>{};

    void recordToken(String raw, int weight) {
      final cleaned = _cleanCandidate(raw);
      if (cleaned == null) return;
      final lower = cleaned.toLowerCase();
      scores[lower] = (scores[lower] ?? 0) + weight;
      // Prefer mixed-case or more specific casing when deduplicating.
      final prev = canonicalForm[lower];
      if (prev == null || _casingScore(cleaned) > _casingScore(prev)) {
        canonicalForm[lower] = cleaned;
      }
    }

    if (cleanWorkspace.isNotEmpty) {
      recordToken(cleanWorkspace, 100);
    }

    for (var i = 0; i < window.length; i++) {
      final rawText = window[i];
      if (rawText.trim().isEmpty) continue;
      // Strip emails, URLs, and secret/API-key shaped tokens BEFORE token
      // extraction so neither email local-parts (e.g. alice_smith@company.com)
      // nor hyphenated secret segments (e.g. sk-proj-... / sk-ant-api03-...)
      // can leak into outbound STT corpus biasing.
      final text = rawText
          .replaceAll(_emailPattern, ' ')
          .replaceAll(_urlPattern, ' ')
          .replaceAll(_inlineSecretPattern, ' ');
      // More recent turns get higher recency weight.
      final recencyBonus = (i + 1) * 2;

      for (final m in _backtickPattern.allMatches(text)) {
        final inside = m.group(1)?.trim() ?? '';
        if (inside.isEmpty || inside.contains(' ')) continue;
        final token = inside.contains('/') || inside.contains('\\')
            ? p.basename(inside)
            : inside;
        if (_singleTechTokenPattern.hasMatch(token)) {
          recordToken(token, 12 + recencyBonus);
        }
      }

      for (final m in _camelPascalPattern.allMatches(text)) {
        final token = m.group(0)!;
        if (!_stopProseWords.contains(token.toLowerCase())) {
          recordToken(token, 8 + recencyBonus);
        }
      }

      for (final m in _snakeKebabFilePattern.allMatches(text)) {
        recordToken(m.group(0)!, 8 + recencyBonus);
      }

      for (final m in _acronymPattern.allMatches(text)) {
        final acr = m.group(0)!;
        if (!_stopAcronyms.contains(acr)) {
          recordToken(acr, 5 + recencyBonus);
        }
      }

      for (final m in _capitalizedWordPattern.allMatches(text)) {
        final word = m.group(0)!;
        final lower = word.toLowerCase();
        if (_stopProseWords.contains(lower)) continue;
        final baseLower = lower.replaceFirst(_trailingDigitsPattern, '');
        if (_knownTechProperNouns.contains(lower) ||
            _knownTechProperNouns.contains(baseLower)) {
          recordToken(word, 7 + recencyBonus);
        } else if (word.length >= 3 &&
            _isLocallyAdjacentToCjk(text, m.start, m.end)) {
          // Latin capitalized nouns directly embedded inside CJK prose are
          // overwhelmingly product/tool/framework names (e.g. "用 Alacritty 跑").
          recordToken(word, 5 + recencyBonus);
        }
      }
    }

    if (scores.isEmpty) {
      return VoiceSttContextSidecar.empty;
    }

    final rankedKeys = scores.keys.toList()
      ..sort((a, b) {
        final cmp = scores[b]!.compareTo(scores[a]!);
        if (cmp != 0) return cmp;
        return canonicalForm[a]!.compareTo(canonicalForm[b]!);
      });

    final topTerms = <String>[];
    for (final key in rankedKeys) {
      if (topTerms.length >= maxTermCount) break;
      topTerms.add(canonicalForm[key]!);
    }

    final corpus = _formatBoundedCorpus(
      workspaceName: cleanWorkspace,
      terms: topTerms,
      maxChars: maxChars,
    );

    return VoiceSttContextSidecar(
      workspaceName: cleanWorkspace,
      terms: List<String>.unmodifiable(topTerms),
      corpusText: corpus,
    );
  }

  static bool _isLocallyAdjacentToCjk(String text, int start, int end) {
    final beforeStart = start > 4 ? start - 4 : 0;
    final afterEnd = end + 4 < text.length ? end + 4 : text.length;
    final before = text.substring(beforeStart, start);
    final after = text.substring(end, afterEnd);
    return _cjkPattern.hasMatch(before) || _cjkPattern.hasMatch(after);
  }

  static String _sanitizeWorkspaceName(String? workspacePath) {
    final trimmed = workspacePath?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    final normalized = trimmed.replaceAll('\\', '/');
    final base = p.posix.basename(normalized).trim();
    if (base.isEmpty || base == '.' || base == '/') return '';
    return _cleanCandidate(base) ?? '';
  }

  static String? _cleanCandidate(String raw) {
    var token = raw.trim();
    while (token.isNotEmpty &&
        (token.startsWith('.') ||
            token.startsWith('/') ||
            token.startsWith('-') ||
            token.startsWith('_'))) {
      token = token.substring(1);
    }
    while (token.isNotEmpty &&
        (token.endsWith('.') ||
            token.endsWith(',') ||
            token.endsWith(':') ||
            token.endsWith(';'))) {
      token = token.substring(0, token.length - 1);
    }
    if (token.length < 2 || token.length > 44) return null;
    // Strictly ASCII technical tokens only (never leak non-ASCII prose/slang).
    if (!_singleTechTokenPattern.hasMatch(token)) return null;
    if (token.contains('@') || token.contains('://')) return null;
    if (_ipv4Pattern.hasMatch(token)) return null;
    if (_secretPrefixPattern.hasMatch(token)) return null;
    if (_longHexOrTokenPattern.hasMatch(token)) return null;
    // Reject pure numbers.
    if (RegExp(r'^\d+$').hasMatch(token)) return null;
    return token;
  }

  static int _casingScore(String token) {
    var hasUpper = false;
    var hasLower = false;
    for (var i = 0; i < token.length; i++) {
      final cu = token.codeUnitAt(i);
      if (cu >= 65 && cu <= 90) hasUpper = true;
      if (cu >= 97 && cu <= 122) hasLower = true;
    }
    if (hasUpper && hasLower) return 2;
    if (hasUpper) return 1;
    return 0;
  }

  static String _formatBoundedCorpus({
    required String workspaceName,
    required List<String> terms,
    required int maxChars,
  }) {
    if (maxChars <= 0) return '';
    final buf = StringBuffer();
    var count = 0;
    for (final term in terms) {
      final sep = count == 0 ? '' : ', ';
      if (buf.length + sep.length + term.length > maxChars) break;
      buf.write(sep);
      buf.write(term);
      count++;
    }
    if (buf.isEmpty && workspaceName.isNotEmpty) {
      return workspaceName.length <= maxChars
          ? workspaceName
          : workspaceName.substring(0, maxChars);
    }
    return buf.toString();
  }
}
