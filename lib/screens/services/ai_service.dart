import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../l10n/app_localizations.dart';

/// Why the last AI call failed (null on success).
enum AIError {
  notConfigured,
  invalidKey,
  modelUnavailable,
  rateLimited,
  network,
  emptyResponse,
  unknown,
}

class AIService {
  // Groq model IDs — change here only.
  static const String _textModel = 'openai/gpt-oss-120b';
  static const String _visionModel = 'qwen/qwen3.8-27b';

  static const String _apiUrl =
      'https://api.groq.com/openai/v1/chat/completions';

  // Supplied at build time: flutter run --dart-define=GROQ_API_KEY=...
  static const String _apiKey = String.fromEnvironment('GROQ_API_KEY');

  /// True when an API key was provided via --dart-define.
  static bool get isConfigured => _apiKey.isNotEmpty;

  /// Reason the most recent call failed, or null if it succeeded.
  static AIError? lastError;

  /// Localized, user-facing message for [error].
  static String errorMessage(AppLocalizations l10n, AIError? error) {
    switch (error) {
      case AIError.notConfigured:
        return l10n.aiErrorNotConfigured;
      case AIError.invalidKey:
        return l10n.aiErrorInvalidKey;
      case AIError.modelUnavailable:
        return l10n.aiErrorModelUnavailable;
      case AIError.rateLimited:
        return l10n.aiErrorRateLimited;
      case AIError.network:
        return l10n.aiErrorNetwork;
      case AIError.emptyResponse:
      case AIError.unknown:
      case null:
        return l10n.aiErrorGeneric;
    }
  }

  static const String _systemPrompt = '''You are a helpful assistant
for Muscat Municipality's reporting system in Oman. Help citizens
submit issue reports, track complaints, and understand services.
Keep responses concise, friendly, and focused on municipality services.
Respond in the same language the user writes in (Arabic or English).
If asked about unrelated topics, politely redirect to municipality services.''';

  // ── SHARED REQUEST ───────────────────────────────────────────────
  // `content` is a String for text messages, or a List of parts
  // (text + image_url) for vision requests.
  // Returns the assistant's text, or null on failure (see [lastError]).
  static Future<String?> _post(
      List<Map<String, dynamic>> messages, {
        String model = _textModel,
        int maxTokens = 1024,
        Duration timeout = const Duration(seconds: 30),
      }) async {
    lastError = null;
    if (!isConfigured) {
      debugPrint('🔴 Groq: GROQ_API_KEY not set (use --dart-define)');
      lastError = AIError.notConfigured;
      return null;
    }
    try {
      debugPrint('🔵 Groq request: model=$model max_tokens=$maxTokens');
      final response = await http.post(
        Uri.parse(_apiUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_apiKey',
        },
        body: jsonEncode({
          'model': model,
          'messages': [
            {'role': 'system', 'content': _systemPrompt},
            ...messages,
          ],
          'max_tokens': maxTokens,
          'temperature': 0.7,
          // gpt-oss reasons before answering; keep reasoning short so
          // tokens are left for the visible answer.
          if (model == _textModel) 'reasoning_effort': 'low',
        }),
      ).timeout(timeout);

      if (response.statusCode != 200) {
        lastError = _errorForStatus(response.statusCode);
        debugPrint('🔴 Groq HTTP ${response.statusCode} '
            '(model=$model) -> ${lastError!.name}');
        return null;
      }

      final data = jsonDecode(utf8.decode(response.bodyBytes));
      final choices = data is Map ? data['choices'] : null;
      final choice =
          choices is List && choices.isNotEmpty ? choices.first : null;
      final message = choice is Map ? choice['message'] : null;
      final content = message is Map ? message['content'] : null;
      final text = content is String ? content.trim() : '';
      if (text.isEmpty) {
        final finish = choice is Map ? choice['finish_reason'] : null;
        debugPrint('🔴 Groq: empty content '
            '(finish_reason=$finish, model=$model)');
        lastError = AIError.emptyResponse;
        return null;
      }
      return text;
    } on TimeoutException {
      debugPrint('🔴 Groq: request timed out (model=$model)');
      lastError = AIError.network;
      return null;
    } on SocketException catch (e) {
      debugPrint('🔴 Groq: network error: ${e.message}');
      lastError = AIError.network;
      return null;
    } on http.ClientException catch (e) {
      debugPrint('🔴 Groq: client error: ${e.message}');
      lastError = AIError.network;
      return null;
    } catch (e) {
      debugPrint('🔴 Groq: unexpected error: ${e.runtimeType}');
      lastError = AIError.unknown;
      return null;
    }
  }

  static AIError _errorForStatus(int status) {
    switch (status) {
      case 401:
        return AIError.invalidKey;
      case 400:
      case 404:
        return AIError.modelUnavailable;
      case 429:
        return AIError.rateLimited;
      default:
        return AIError.unknown;
    }
  }

  // Removes <think> blocks and ```json fences around a JSON answer.
  static String _stripFences(String text) => text
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '')
      .trim()
      .replaceAll('```json', '')
      .replaceAll('```', '')
      .trim();

  // ── CHATBOT ──────────────────────────────────────────────────────
  /// Returns the reply, or null on failure — show
  /// [errorMessage] with [lastError] in that case.
  static Future<String?> chat({
    required List<Map<String, String>> messages,
  }) =>
      _post(messages);

  // ── AUTOCOMPLETE ─────────────────────────────────────────────────
  static Future<List<String>> getIssueSuggestions({
    required String issueType,
    required String partialTitle,
  }) async {
    if (partialTitle.trim().length < 3) return [];

    final text = await _post([
      {
        'role': 'user',
        'content':
        'Generate exactly 3 short issue title suggestions for a municipality report.\n'
            'Issue type: $issueType\n'
            'Partial title: "$partialTitle"\n'
            'Respond ONLY with a JSON array of 3 strings. Example: ["Title 1","Title 2","Title 3"]',
      }
    ], maxTokens: 512);

    if (text == null) return [];

    try {
      final List<dynamic> list = jsonDecode(_stripFences(text));
      return list.map((s) => s.toString()).toList();
    } catch (_) {
      return [];
    }
  }

  // ── IMPROVE DESCRIPTION ──────────────────────────────────────────
  /// Returns the improved text, or null on failure (see [lastError]).
  static Future<String?> improveDescription({
    required String issueType,
    required String roughDescription,
  }) async {
    if (roughDescription.trim().length < 10) return roughDescription;

    return _post([
      {
        'role': 'user',
        'content':
        'Improve this municipality issue description to be clear and professional.\n'
            'Issue type: $issueType\n'
            'Description: "$roughDescription"\n'
            'Return ONLY the improved description. Max 150 words. '
            'Keep the same language (Arabic or English).',
      }
    ]);
  }

  // ── PRIORITY SCORING ─────────────────────────────────────────────
  static const _priorities = {'low', 'medium', 'high', 'critical'};

  static Future<Map<String, String>> scoreIssuePriority({
    required String title,
    required String description,
    required String issueType,
  }) async {
    const fallback = {'priority': 'medium', 'reason': ''};

    try {
      final text = await _post([
        {
          'role': 'user',
          'content':
          'Classify the priority of this municipality issue report.\n'
              'Issue type: $issueType\n'
              'Title: "$title"\n'
              'Description: "$description"\n\n'
              'Priority rules:\n'
              '- critical: danger to life or safety (exposed wires, flooding, collapsed structure)\n'
              '- high: major disruption (road blocked, no water/electricity)\n'
              '- medium: inconvenience (pothole, broken light)\n'
              '- low: cosmetic or minor\n\n'
              'Respond ONLY with JSON, no other text:\n'
              '{"priority":"low|medium|high|critical","reason":"one short sentence"}\n'
              'The "reason" MUST be written in the same language as the description '
              '(Arabic or English).',
        }
      ], timeout: const Duration(seconds: 15));

      if (text == null) return Map.of(fallback);

      final decoded = jsonDecode(_stripFences(text)) as Map<String, dynamic>;
      final priority =
      decoded['priority']?.toString().trim().toLowerCase() ?? '';
      if (!_priorities.contains(priority)) return Map.of(fallback);
      return {
        'priority': priority,
        'reason': decoded['reason']?.toString().trim() ?? '',
      };
    } catch (e) {
      debugPrint('🔴 Priority parse error: ${e.runtimeType}');
      return Map.of(fallback);
    }
  }

  // ── ADMIN INSIGHTS ───────────────────────────────────────────────
  static Future<List<String>> generateAdminInsights({
    required Map<String, dynamic> summary,
    required bool isArabic,
  }) async {
    final language = isArabic ? 'Arabic' : 'English';
    final actionPrefix = isArabic ? 'الإجراء:' : 'Action:';

    try {
      final text = await _post([
        {
          'role': 'user',
          'content':
          'You are analysing aggregated statistics for a municipality '
              'issue-reporting system (admin dashboard).\n'
              'Summary (JSON):\n${jsonEncode(summary)}\n\n'
              'Respond ONLY with a JSON array of exactly 4 short strings, '
              'no other text:\n'
              '- items 1-3: insights drawn from the data\n'
              '- item 4: one recommended action that starts with "$actionPrefix"\n'
              'Rules:\n'
              '- Use ONLY numbers that appear in the summary. Do not invent, '
              'estimate or calculate new figures.\n'
              '- Each string max 20 words.\n'
              '- Write all 4 strings in $language.',
        }
      ], maxTokens: 1536);

      if (text == null) return [];

      final List<dynamic> list = jsonDecode(_stripFences(text));
      final insights = list
          .map((s) => s.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (insights.length < 4) return [];
      return insights.take(4).toList();
    } catch (e) {
      debugPrint('🔴 Insights parse error: ${e.runtimeType}');
      lastError = AIError.unknown;
      return [];
    }
  }

  // ── PHOTO ANALYSIS ───────────────────────────────────────────────
  static const int _maxBase64ImageLength = 3500000; // ~3.5MB
  static const _severities = {'low', 'medium', 'high', 'critical'};

  static Future<Map<String, String>?> analyzeIssuePhoto({
    required File image,
    required List<String> issueTypes,
    required bool isArabic,
  }) async {
    try {
      final base64Image = base64Encode(await image.readAsBytes());
      if (base64Image.length > _maxBase64ImageLength) {
        debugPrint('🔴 Photo too large for analysis: ${base64Image.length}');
        lastError = AIError.unknown;
        return null;
      }
      final mime =
      image.path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
      final language = isArabic ? 'Arabic' : 'English';

      final text = await _post(
        [
          {
            'role': 'user',
            'content': [
              {
                'type': 'text',
                'text':
                'This photo was taken by a citizen reporting a municipality '
                    'issue. Describe only what is clearly visible.\n'
                    'Respond ONLY with JSON, no other text:\n'
                    '{"issueType":"...","title":"...","description":"...",'
                    '"severity":"low|medium|high|critical"}\n'
                    'Rules:\n'
                    '- issueType MUST be exactly one of: ${jsonEncode(issueTypes)}. '
                    'If nothing fits, use "Other" if it is in the list.\n'
                    '- title: 5 to 10 words.\n'
                    '- description: 2 to 3 sentences, factual, no guessing '
                    'about causes or things not visible.\n'
                    '- severity: critical = danger to life or safety, '
                    'high = major disruption, medium = inconvenience, '
                    'low = cosmetic or minor.\n'
                    '- Write title and description in $language.',
              },
              {
                'type': 'image_url',
                'image_url': {'url': 'data:$mime;base64,$base64Image'},
              },
            ],
          }
        ],
        model: _visionModel,
        maxTokens: 1024,
        timeout: const Duration(seconds: 30),
      );

      if (text == null) return null;

      final decoded = jsonDecode(_stripFences(text)) as Map<String, dynamic>;

      final title = decoded['title']?.toString().trim() ?? '';
      final description = decoded['description']?.toString().trim() ?? '';
      if (title.isEmpty || description.isEmpty) {
        lastError = AIError.emptyResponse;
        return null;
      }

      final severity =
      decoded['severity']?.toString().trim().toLowerCase() ?? '';

      return {
        'issueType':
        _matchIssueType(decoded['issueType']?.toString(), issueTypes),
        'title': title,
        'description': description,
        'severity': _severities.contains(severity) ? severity : 'medium',
      };
    } catch (e) {
      debugPrint('🔴 Photo analysis error: ${e.runtimeType}');
      lastError = AIError.unknown;
      return null;
    }
  }

  // Returns the matching entry from [issueTypes], "Other" if present,
  // or '' when nothing matches.
  static String _matchIssueType(String? suggested, List<String> issueTypes) {
    final s = suggested?.trim().toLowerCase() ?? '';
    for (final type in issueTypes) {
      if (type.trim().toLowerCase() == s) return type;
    }
    for (final type in issueTypes) {
      if (type.trim().toLowerCase() == 'other') return type;
    }
    return '';
  }
}
