import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

void main() {
  runApp(const DictationApp());
}

/// 웹 버전의 CSS 변수와 같은 팔레트. 라이트/다크 두 벌을 그대로 옮겼다.
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.bg,
    required this.card,
    required this.text,
    required this.muted,
    required this.accent,
    required this.accentActive,
    required this.border,
  });

  final Color bg;
  final Color card;
  final Color text;
  final Color muted;
  final Color accent;
  final Color accentActive;
  final Color border;

  static const light = Palette(
    bg: Color(0xFFF5F6F8),
    card: Color(0xFFFFFFFF),
    text: Color(0xFF1A1D21),
    muted: Color(0xFF8A919C),
    accent: Color(0xFF2563EB),
    accentActive: Color(0xFFDC2626),
    border: Color(0xFFE2E5EA),
  );

  static const dark = Palette(
    bg: Color(0xFF14161A),
    card: Color(0xFF1E2127),
    text: Color(0xFFE8EAED),
    muted: Color(0xFF7D8590),
    accent: Color(0xFF2563EB),
    accentActive: Color(0xFFDC2626),
    border: Color(0xFF2E323A),
  );

  @override
  ThemeExtension<Palette> copyWith() => this;

  @override
  ThemeExtension<Palette> lerp(ThemeExtension<Palette>? other, double t) => this;
}

class DictationApp extends StatelessWidget {
  const DictationApp({super.key});

  ThemeData _theme(Brightness brightness, Palette palette) {
    return ThemeData(
      brightness: brightness,
      scaffoldBackgroundColor: palette.bg,
      fontFamily: null, // 시스템 기본 서체(iOS: SF/Apple SD Gothic Neo)
      colorScheme: ColorScheme.fromSeed(
        seedColor: palette.accent,
        brightness: brightness,
      ),
      extensions: [palette],
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '받아쓰기',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: _theme(Brightness.light, Palette.light),
      darkTheme: _theme(Brightness.dark, Palette.dark),
      home: const DictationPage(),
    );
  }
}

class LanguageOption {
  const LanguageOption(this.label, this.localeId);
  final String label;
  final String localeId;
}

const _languages = [
  LanguageOption('한국어', 'ko_KR'),
  LanguageOption('English', 'en_US'),
  LanguageOption('日本語', 'ja_JP'),
  LanguageOption('中文', 'zh_CN'),
];

const _storageText = 'dictation.text';
const _storageLang = 'dictation.lang';
const _storageAutoScroll = 'dictation.autoscroll';

class DictationPage extends StatefulWidget {
  const DictationPage({super.key});

  @override
  State<DictationPage> createState() => _DictationPageState();
}

class _DictationPageState extends State<DictationPage>
    with SingleTickerProviderStateMixin {
  final _speech = SpeechToText();
  final _scrollController = ScrollController();
  late final AnimationController _pulse;

  SharedPreferences? _prefs;
  List<LocaleName> _availableLocales = const [];

  /// 사용자가 켜둔 상태인지. 세션이 끝났을 때 자동 재시작할지 판단하는 기준.
  bool _listening = false;
  bool _available = false;

  /// 확정된 텍스트. 최종 결과가 도착하는 즉시 커밋한다.
  String _committed = '';
  String _interim = '';

  /// 한 세션 안에서 이미 커밋한 최종 텍스트. 같은 내용이 두 번 커밋되는 것을 막는다.
  /// iOS는 세션이 끝나지 않은 채로 최종 결과를 여러 번 보내면서
  /// 앞선 문장을 누적해 되돌려주기 때문에 델타만 잘라내야 한다.
  String _sessionFinal = '';

  String _status = '';
  bool _statusIsError = false;
  String _lang = _languages.first.localeId;
  bool _autoScroll = true;
  Timer? _restartTimer;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    _bootstrap();
  }

  @override
  void dispose() {
    _restartTimer?.cancel();
    _pulse.dispose();
    _scrollController.dispose();
    _speech.cancel();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final prefs = await SharedPreferences.getInstance();
    final savedLang = prefs.getString(_storageLang);
    setState(() {
      _prefs = prefs;
      _committed = prefs.getString(_storageText) ?? '';
      _autoScroll = prefs.getBool(_storageAutoScroll) ?? true;
      if (savedLang != null &&
          _languages.any((l) => l.localeId == savedLang)) {
        _lang = savedLang;
      }
    });
    _scrollToBottomLater();

    // initialize()가 마이크 / 음성 인식 권한을 요청한다.
    final available = await _speech.initialize(
      onStatus: _onStatus,
      onError: _onError,
    );
    if (!mounted) return;

    if (!available) {
      setState(() {
        _available = false;
        _status = '음성 인식을 사용할 수 없습니다. 설정에서 마이크와 음성 인식 권한을 허용해 주세요.';
        _statusIsError = true;
      });
      return;
    }

    final locales = await _speech.locales();
    if (!mounted) return;
    setState(() {
      _available = true;
      _availableLocales = locales;
    });
  }

  /// 플랫폼이 돌려주는 localeId 표기가 iOS('ko-KR')와 Android('ko_KR')로 갈리므로
  /// 정규화해서 맞춰본 뒤, 없으면 언어 코드만으로 다시 찾는다.
  String? _resolveLocaleId(String want) {
    String norm(String v) => v.replaceAll('-', '_').toLowerCase();
    final target = norm(want);
    for (final locale in _availableLocales) {
      if (norm(locale.localeId) == target) return locale.localeId;
    }
    final language = target.split('_').first;
    for (final locale in _availableLocales) {
      if (norm(locale.localeId).startsWith(language)) return locale.localeId;
    }
    return null;
  }

  // ---------------------------------------------------------------- 인식 세션

  void _startSession() {
    _sessionFinal = '';
    _speech.listen(
      onResult: _onResult,
      listenOptions: SpeechListenOptions(
        localeId: _resolveLocaleId(_lang) ?? _lang,
        partialResults: true,
        listenMode: ListenMode.dictation,
        cancelOnError: false,
        // 침묵이 이어져도 곧바로 끊지 않는다. 끊기면 _onStatus에서 다시 시작한다.
        pauseFor: const Duration(seconds: 5),
        listenFor: const Duration(minutes: 5),
      ),
    );
  }

  void _start() {
    setState(() {
      _listening = true;
      _status = '듣는 중… 말씀하세요.';
      _statusIsError = false;
    });
    _pulse.repeat();
    _startSession();
  }

  void _stop() {
    _restartTimer?.cancel();
    setState(() {
      _listening = false;
      if (!_statusIsError) _status = '';
    });
    _pulse.stop();
    _pulse.value = 0;
    _speech.stop();
    // 마지막 중간 결과는 버린다 (웹 버전의 onend와 동일)
    setState(() => _interim = '');
  }

  void _onResult(SpeechRecognitionResult result) {
    final words = result.recognizedWords;
    if (result.finalResult) {
      // 세션 안에서 누적되어 오는 경우 이미 커밋한 부분을 잘라낸다.
      var fresh = words;
      if (_sessionFinal.isNotEmpty && words.startsWith(_sessionFinal)) {
        fresh = words.substring(_sessionFinal.length);
      }
      fresh = fresh.trim();
      if (fresh.isNotEmpty) {
        _sessionFinal = words;
        _committed = '${_committed.trimRight()} $fresh'.trimLeft();
        _prefs?.setString(_storageText, _committed);
      }
      _render(interim: '');
    } else {
      _render(interim: words);
    }
  }

  void _onStatus(String status) {
    if (status == SpeechToText.listeningStatus) return;

    // done / notListening: 엔진이 세션을 스스로 끝낸 것.
    // 사용자가 켜둔 상태라면 다시 시작해서 연속 인식처럼 동작시킨다.
    if (_listening) {
      _restartTimer?.cancel();
      _restartTimer = Timer(const Duration(milliseconds: 150), () {
        if (!mounted || !_listening) return;
        _startSession();
      });
    } else if (mounted) {
      setState(() => _interim = '');
    }
  }

  void _onError(SpeechRecognitionError error) {
    // 권한 거부는 복구 불가 — 멈추고 안내한다.
    if (error.errorMsg.contains('permission') ||
        error.errorMsg.contains('denied')) {
      _restartTimer?.cancel();
      _pulse.stop();
      _pulse.value = 0;
      if (!mounted) return;
      setState(() {
        _listening = false;
        _interim = '';
        _status = '마이크 권한이 거부되었습니다. 설정에서 마이크를 허용해 주세요.';
        _statusIsError = true;
      });
      return;
    }
    // no_match, speech_timeout 등은 _onStatus의 자동 재시작에 맡긴다.
  }

  // -------------------------------------------------------------------- 렌더

  bool get _isNearBottom {
    if (!_scrollController.hasClients) return true;
    final position = _scrollController.position;
    return position.maxScrollExtent - position.pixels < 40;
  }

  void _render({required String interim}) {
    if (!mounted) return;
    // 내용이 바뀌면 스크롤 범위가 변하므로, 갱신 전 위치로 판단해 둔다.
    final shouldScroll = _autoScroll && _isNearBottom;
    setState(() => _interim = interim);
    if (shouldScroll) _scrollToBottomLater();
  }

  void _scrollToBottomLater() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  void _showToast(String message) {
    final palette = Theme.of(context).extension<Palette>()!;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.bg, fontSize: 14),
          ),
          backgroundColor: palette.text,
          behavior: SnackBarBehavior.floating,
          width: 200,
          duration: const Duration(milliseconds: 1800),
          shape: const StadiumBorder(),
        ),
      );
  }

  void _clear() {
    setState(() {
      _committed = '';
      _interim = '';
    });
    _prefs?.remove(_storageText);
    _showToast('지웠습니다');
  }

  Future<void> _copy() async {
    final text = _committed.trim();
    if (text.isEmpty) {
      _showToast('복사할 내용이 없습니다');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) _showToast('복사했습니다');
  }

  void _onLangChanged(String? value) {
    if (value == null) return;
    setState(() => _lang = value);
    _prefs?.setString(_storageLang, value);
    // 언어를 바꾸면 현재 세션을 끊는다. _onStatus에서 새 언어로 재시작된다.
    if (_listening) _speech.stop();
  }

  void _onAutoScrollChanged(bool value) {
    setState(() => _autoScroll = value);
    _prefs?.setBool(_storageAutoScroll, value);
    // 다시 켜는 순간 최신 내용이 보이도록 즉시 맨 아래로 이동
    if (value) _scrollToBottomLater();
  }

  // ------------------------------------------------------------------ 위젯

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<Palette>()!;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                children: [
                  _buildHeader(palette),
                  const SizedBox(height: 16),
                  Expanded(child: _buildTranscript(palette)),
                  const SizedBox(height: 16),
                  _buildStatus(palette),
                  const SizedBox(height: 16),
                  _buildControls(palette),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(Palette palette) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 좁은 화면에서는 '자동 스크롤' 글자를 접고 스위치만 남긴다.
        final showLabel = constraints.maxWidth >= 380;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '🎙️ 받아쓰기',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Tooltip(
                message: '새 텍스트가 들어올 때 맨 아래로 자동 스크롤',
                child: Row(
                  children: [
                    Transform.scale(
                      scale: 0.85,
                      child: Switch(
                        value: _autoScroll,
                        onChanged: _onAutoScrollChanged,
                        activeThumbColor: Colors.white,
                        activeTrackColor: palette.accent,
                        inactiveTrackColor: palette.border,
                        inactiveThumbColor: Colors.white,
                        trackOutlineColor:
                            const WidgetStatePropertyAll(Colors.transparent),
                      ),
                    ),
                    if (showLabel)
                      Text(
                        '자동 스크롤',
                        style: TextStyle(fontSize: 13, color: palette.muted),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _buildLangSelect(palette),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLangSelect(Palette palette) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: palette.card,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButton<String>(
        value: _lang,
        onChanged: _onLangChanged,
        underline: const SizedBox.shrink(),
        isDense: true,
        borderRadius: BorderRadius.circular(10),
        dropdownColor: palette.card,
        icon: Icon(Icons.expand_more, size: 18, color: palette.muted),
        style: TextStyle(fontSize: 14, color: palette.text),
        items: [
          for (final language in _languages)
            DropdownMenuItem(value: language.localeId, child: Text(language.label)),
        ],
      ),
    );
  }

  Widget _buildTranscript(Palette palette) {
    final finalText = _committed.trimLeft();
    final isEmpty = finalText.isEmpty && _interim.isEmpty;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.card,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Scrollbar(
        controller: _scrollController,
        child: SingleChildScrollView(
          controller: _scrollController,
          padding: const EdgeInsets.all(18),
          child: SizedBox(
            width: double.infinity,
            child: isEmpty
                ? Text(
                    '마이크 버튼을 누르고 말하면 여기에 표시됩니다.',
                    style: TextStyle(
                      fontSize: 17,
                      height: 1.7,
                      color: palette.muted,
                    ),
                  )
                : SelectableText.rich(
                    TextSpan(
                      style: TextStyle(
                        fontSize: 17,
                        height: 1.7,
                        color: palette.text,
                      ),
                      children: [
                        if (finalText.isNotEmpty) TextSpan(text: finalText),
                        if (_interim.isNotEmpty)
                          TextSpan(
                            text: '${finalText.isNotEmpty ? ' ' : ''}$_interim',
                            style: TextStyle(color: palette.muted),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatus(Palette palette) {
    return SizedBox(
      height: 20,
      child: Text(
        _status,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 14,
          color: _statusIsError ? palette.accentActive : palette.muted,
        ),
      ),
    );
  }

  Widget _buildControls(Palette palette) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _SideButton(
          palette: palette,
          icon: '🗑️',
          tooltip: '지우기',
          onPressed: _clear,
        ),
        const SizedBox(width: 28),
        _MicButton(
          palette: palette,
          listening: _listening,
          enabled: _available,
          pulse: _pulse,
          onPressed: () => _listening ? _stop() : _start(),
        ),
        const SizedBox(width: 28),
        _SideButton(
          palette: palette,
          icon: '📋',
          tooltip: '복사',
          onPressed: _copy,
        ),
      ],
    );
  }
}

/// 눌렀을 때 살짝 줄어드는(0.92) 원형 보조 버튼.
class _SideButton extends StatefulWidget {
  const _SideButton({
    required this.palette,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final Palette palette;
  final String icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_SideButton> createState() => _SideButtonState();
}

class _SideButtonState extends State<_SideButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _pressed ? 0.92 : 1,
          duration: const Duration(milliseconds: 100),
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: widget.palette.card,
              shape: BoxShape.circle,
              border: Border.all(color: widget.palette.border),
            ),
            alignment: Alignment.center,
            child: Text(widget.icon, style: const TextStyle(fontSize: 20)),
          ),
        ),
      ),
    );
  }
}

/// 듣는 중에는 빨갛게 바뀌고 링이 퍼져나가는(CSS pulse) 메인 버튼.
class _MicButton extends StatefulWidget {
  const _MicButton({
    required this.palette,
    required this.listening,
    required this.enabled,
    required this.pulse,
    required this.onPressed,
  });

  final Palette palette;
  final bool listening;
  final bool enabled;
  final AnimationController pulse;
  final VoidCallback onPressed;

  @override
  State<_MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<_MicButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final color = widget.listening ? palette.accentActive : palette.accent;

    return Tooltip(
      message: widget.listening ? '받아쓰기 중지' : '받아쓰기 시작',
      child: Opacity(
        opacity: widget.enabled ? 1 : 0.4,
        child: GestureDetector(
          onTapDown:
              widget.enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel:
              widget.enabled ? () => setState(() => _pressed = false) : null,
          onTap: widget.enabled ? widget.onPressed : null,
          child: AnimatedScale(
            scale: _pressed ? 0.94 : 1,
            duration: const Duration(milliseconds: 100),
            child: AnimatedBuilder(
              animation: widget.pulse,
              builder: (context, child) {
                // CSS: 0% spread 0 / opacity .45 → 50% spread 14 / opacity 0
                final t = Curves.easeInOut.transform(
                  widget.pulse.value < 0.5
                      ? widget.pulse.value * 2
                      : (1 - widget.pulse.value) * 2,
                );
                return Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.35),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                      if (widget.listening)
                        BoxShadow(
                          color: color.withValues(alpha: 0.45 * (1 - t)),
                          spreadRadius: 14 * t,
                        ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: child,
                );
              },
              child: Text(
                widget.listening ? '⏹' : '🎤',
                style: const TextStyle(fontSize: 30, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
