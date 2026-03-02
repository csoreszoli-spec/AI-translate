// ============================================================================
// Felirat AI – Flutter Android App
// ============================================================================
// Telepítés:
//   1. flutter create felirat_ai && cd felirat_ai
//   2. Másold ezt a fájlt: lib/main.dart
//   3. pubspec.yaml-ba add hozzá a függőségeket (lentebb)
//   4. flutter pub get
//   5. flutter build apk --release
//
// pubspec.yaml dependencies:
//   http: ^1.2.0
//   file_picker: ^8.0.0
//   path_provider: ^2.1.0
//   permission_handler: ^11.3.0
//   open_file: ^3.3.2
//   dio: ^5.4.0
// ============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:open_file/open_file.dart';

// ── Konfiguráció ─────────────────────────────────────────────────────────────
const String SPACE_BASE = "https://csorike1520-magyar2026.hf.space";

const Map<String, String> LANGUAGES = {
  "🇭🇺 Magyar": "Hungarian",
  "🇬🇧 Angol": "English",
  "🇷🇺 Orosz": "Russian",
  "🇺🇦 Ukrán": "Ukrainian",
  "🇵🇱 Lengyel": "Polish",
};

void main() {
  runApp(const FeliratAiApp());
}

class FeliratAiApp extends StatelessWidget {
  const FeliratAiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Felirat AI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.dark(
          background: const Color(0xFF0A0A0F),
          surface: const Color(0xFF13131A),
          primary: const Color(0xFF7C6AF7),
          secondary: const Color(0xFFF76A8A),
          onBackground: const Color(0xFFE8E8F0),
        ),
        scaffoldBackgroundColor: const Color(0xFF0A0A0F),
        fontFamily: 'monospace',
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

// ── Főképernyő ────────────────────────────────────────────────────────────────
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

enum AppState { idle, uploading, transcribing, editing, burning, done, error }

class _HomeScreenState extends State<HomeScreen> {
  File? _selectedFile;
  String _selectedLang = "Hungarian";
  String _bgStyle = "Outline Only";
  double _fontSize = 24;
  double _marginV = 10;
  String _srtContent = "";
  String? _resultVideoPath;
  AppState _state = AppState.idle;
  String _statusMsg = "";
  String _errorMsg = "";
  final _srtController = TextEditingController();
  final _dio = Dio();

  // ── Fájl kiválasztás ────────────────────────────────────────────────────────
  Future<void> _pickVideo() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.video);
    if (result != null && result.files.single.path != null) {
      setState(() {
        _selectedFile = File(result.files.single.path!);
        _state = AppState.idle;
        _resultVideoPath = null;
        _srtContent = "";
      });
    }
  }

  // ── Gradio fájl feltöltés ───────────────────────────────────────────────────
  Future<Map<String, dynamic>> _uploadFile(File file) async {
    setState(() => _statusMsg = "Feltöltés a szerverre...");
    final formData = FormData.fromMap({
      'files': await MultipartFile.fromFile(file.path, filename: file.path.split('/').last),
    });
    final res = await _dio.post('$SPACE_BASE/upload', data: formData);
    final List uploaded = res.data;
    return {'path': uploaded[0], 'orig_name': file.path.split('/').last};
  }

  // ── Gradio Queue API ────────────────────────────────────────────────────────
  Future<List<dynamic>> _gradioPredictPolling(int fnIndex, List<dynamic> data) async {
    final sessionHash = DateTime.now().millisecondsSinceEpoch.toString();

    // Queue-ba helyezés
    final joinRes = await _dio.post('$SPACE_BASE/queue/join',
        data: jsonEncode({
          'fn_index': fnIndex,
          'data': data,
          'session_hash': sessionHash,
        }),
        options: Options(headers: {'Content-Type': 'application/json'}));

    if (joinRes.statusCode != 200) throw Exception('Queue csatlakozási hiba');

    // Polling SSE helyett HTTP polling (egyszerűbb mobilon)
    for (int i = 0; i < 300; i++) {
      await Future.delayed(const Duration(seconds: 2));
      try {
        final statusRes = await _dio.get('$SPACE_BASE/queue/status',
            queryParameters: {'session_hash': sessionHash});
        final body = statusRes.data;
        if (body['msg'] == 'process_completed') {
          if (body['output']?['error'] != null) {
            throw Exception(body['output']['error']);
          }
          return List<dynamic>.from(body['output']['data'] ?? []);
        }
        if (body['msg'] == 'queue_full') throw Exception('A szerver teli, próbáld később.');
      } catch (e) {
        if (e.toString().contains('szerver')) rethrow;
      }
    }
    throw Exception('Időtúllépés – a szerver nem válaszolt 10 percen belül.');
  }

  // ── Felirat generálás ───────────────────────────────────────────────────────
  Future<void> _generateSubtitles() async {
    if (_selectedFile == null) return;
    setState(() { _state = AppState.uploading; _errorMsg = ""; });

    try {
      final fileObj = await _uploadFile(_selectedFile!);
      setState(() { _state = AppState.transcribing; _statusMsg = "AI feldolgozás folyamatban...\n(ez 2-5 percet vehet igénybe)"; });

      final result = await _gradioPredictPolling(0, [fileObj, _selectedLang]);
      _srtContent = result[0].toString();
      _srtController.text = _srtContent;

      setState(() => _state = AppState.editing);
    } catch (e) {
      setState(() { _state = AppState.error; _errorMsg = e.toString(); });
    }
  }

  // ── Felirat égetés ──────────────────────────────────────────────────────────
  Future<void> _burnSubtitles() async {
    setState(() { _state = AppState.burning; _statusMsg = "Felirat égetése videóba..."; });
    _srtContent = _srtController.text;

    try {
      final fileObj = await _uploadFile(_selectedFile!);
      setState(() => _statusMsg = "Renderelés... (1-3 perc)");

      final result = await _gradioPredictPolling(2, [
        fileObj, _srtContent, _fontSize.toInt(), _bgStyle, _marginV.toInt()
      ]);

      final outFile = result[0] as Map<String, dynamic>;
      final videoUrl = outFile['url'] ?? '$SPACE_BASE/file=${outFile['path']}';

      // Letöltés a telefonra
      setState(() => _statusMsg = "Letöltés...");
      final dir = await getExternalStorageDirectory();
      final savePath = '${dir!.path}/feliratozott_${_selectedFile!.path.split('/').last}';
      await _dio.download(videoUrl, savePath);

      setState(() {
        _resultVideoPath = savePath;
        _state = AppState.done;
      });
    } catch (e) {
      setState(() { _state = AppState.error; _errorMsg = e.toString(); });
    }
  }

  // ── SRT mentése ─────────────────────────────────────────────────────────────
  Future<void> _saveSrt() async {
    final dir = await getExternalStorageDirectory();
    final name = _selectedFile!.path.split('/').last.replaceAll(RegExp(r'\.[^.]+$'), '');
    final srtFile = File('${dir!.path}/${name}_feliratok.srt');
    await srtFile.writeAsString(_srtController.text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('SRT mentve: ${srtFile.path}'), backgroundColor: const Color(0xFF4AF7A0)),
      );
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _buildHeader(),
            const SizedBox(height: 24),

            if (_state == AppState.error) _buildErrorCard(),

            _buildVideoCard(),
            const SizedBox(height: 16),

            if (_state == AppState.idle || _state == AppState.error)
              _buildSettingsCard(),

            if (_state == AppState.uploading || _state == AppState.transcribing || _state == AppState.burning)
              _buildProgressCard(),

            if (_state == AppState.editing) ...[
              const SizedBox(height: 16),
              _buildSrtCard(),
            ],

            if (_state == AppState.done) ...[
              const SizedBox(height: 16),
              _buildResultCard(),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(children: [
      Container(
        width: 44, height: 44,
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Color(0xFF7C6AF7), Color(0xFFF76A8A)]),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Center(child: Text('🎬', style: TextStyle(fontSize: 22))),
      ),
      const SizedBox(width: 12),
      RichText(text: const TextSpan(
        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, fontFamily: 'sans-serif'),
        children: [
          TextSpan(text: 'Felirat', style: TextStyle(color: Color(0xFFE8E8F0))),
          TextSpan(text: 'AI', style: TextStyle(color: Color(0xFF7C6AF7))),
        ],
      )),
    ]);
  }

  Widget _buildCard({required String title, required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF13131A),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF2A2A3A)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(
          fontSize: 11, fontWeight: FontWeight.w700,
          letterSpacing: 2, color: Color(0xFF6B6B8A),
        )),
        const SizedBox(height: 14),
        child,
      ]),
    );
  }

  Widget _buildVideoCard() {
    return _buildCard(
      title: '① VIDEÓ KIVÁLASZTÁSA',
      child: InkWell(
        onTap: (_state == AppState.idle || _state == AppState.error) ? _pickVideo : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            border: Border.all(
              color: _selectedFile != null ? const Color(0xFF4AF7A0) : const Color(0xFF2A2A3A),
              width: 2, style: BorderStyle.solid,
            ),
            borderRadius: BorderRadius.circular(12),
            color: _selectedFile != null ? const Color(0xFF0A1F14) : null,
          ),
          child: _selectedFile == null
            ? Column(children: [
                const Text('📁', style: TextStyle(fontSize: 32)),
                const SizedBox(height: 8),
                const Text('Videó kiválasztása', style: TextStyle(color: Color(0xFFE8E8F0), fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text('mp4, mov, avi, mkv', style: TextStyle(color: Colors.grey[600], fontSize: 12)),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('✅ Kiválasztva:', style: TextStyle(color: Color(0xFF4AF7A0), fontSize: 12)),
                const SizedBox(height: 4),
                Text(_selectedFile!.path.split('/').last,
                  style: const TextStyle(color: Color(0xFFE8E8F0), fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis),
              ]),
        ),
      ),
    );
  }

  Widget _buildSettingsCard() {
    return Column(children: [
      _buildCard(
        title: '② BEÁLLÍTÁSOK',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Célnyelv', style: TextStyle(color: Color(0xFF6B6B8A), fontSize: 12)),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            value: _selectedLang,
            dropdownColor: const Color(0xFF1C1C27),
            decoration: InputDecoration(
              filled: true, fillColor: const Color(0xFF1C1C27),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF2A2A3A))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF2A2A3A))),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            ),
            items: LANGUAGES.entries.map((e) => DropdownMenuItem(value: e.value, child: Text(e.key, style: const TextStyle(color: Color(0xFFE8E8F0))))).toList(),
            onChanged: (v) => setState(() => _selectedLang = v!),
          ),
          const SizedBox(height: 16),

          const Text('Stílus', style: TextStyle(color: Color(0xFF6B6B8A), fontSize: 12)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: ["Outline Only", "Semi-transparent Box", "Solid Black Box"].map((s) {
            final active = s == _bgStyle;
            return GestureDetector(
              onTap: () => setState(() => _bgStyle = s),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: active ? const Color(0x267C6AF7) : const Color(0xFF1C1C27),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: active ? const Color(0xFF7C6AF7) : const Color(0xFF2A2A3A)),
                ),
                child: Text(s, style: TextStyle(fontSize: 11, color: active ? const Color(0xFF7C6AF7) : const Color(0xFF6B6B8A))),
              ),
            );
          }).toList()),

          const SizedBox(height: 16),
          _buildSlider('Betűméret', _fontSize, 16, 48, (v) => setState(() => _fontSize = v)),
          _buildSlider('Pozíció (↕)', _marginV, 10, 150, (v) => setState(() => _marginV = v)),
        ]),
      ),
      const SizedBox(height: 16),
      _buildPrimaryButton('▶  Felirat generálása', _selectedFile != null ? _generateSubtitles : null),
    ]);
  }

  Widget _buildSlider(String label, double value, double min, double max, ValueChanged<double> onChanged) {
    return Row(children: [
      SizedBox(width: 90, child: Text(label, style: const TextStyle(color: Color(0xFF6B6B8A), fontSize: 12))),
      Expanded(child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          activeTrackColor: const Color(0xFF7C6AF7),
          inactiveTrackColor: const Color(0xFF2A2A3A),
          thumbColor: const Color(0xFF7C6AF7),
          overlayColor: const Color(0x267C6AF7),
        ),
        child: Slider(value: value, min: min, max: max, onChanged: onChanged),
      )),
      SizedBox(width: 30, child: Text(value.toInt().toString(), style: const TextStyle(color: Color(0xFF7C6AF7), fontSize: 12))),
    ]);
  }

  Widget _buildProgressCard() {
    return _buildCard(
      title: 'FELDOLGOZÁS...',
      child: Column(children: [
        const LinearProgressIndicator(
          backgroundColor: Color(0xFF2A2A3A),
          valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF7C6AF7)),
        ),
        const SizedBox(height: 16),
        Text(_statusMsg, style: const TextStyle(color: Color(0xFFE8E8F0), fontSize: 13), textAlign: TextAlign.center),
        if (_state == AppState.transcribing)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Az AI elemzi a hangot és fordít.\nNe zárd be az appot!',
              style: TextStyle(color: Color(0xFF6B6B8A), fontSize: 12), textAlign: TextAlign.center),
          ),
      ]),
    );
  }

  Widget _buildSrtCard() {
    return Column(children: [
      _buildCard(
        title: '③ FELIRATOK (szerkeszthető)',
        child: Column(children: [
          TextField(
            controller: _srtController,
            maxLines: 8,
            style: const TextStyle(fontSize: 12, color: Color(0xFFE8E8F0), fontFamily: 'monospace'),
            decoration: InputDecoration(
              filled: true, fillColor: const Color(0xFF1C1C27),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF2A2A3A))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF2A2A3A))),
              contentPadding: const EdgeInsets.all(12),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: _saveSrt,
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Color(0xFF2A2A3A)),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              child: const Text('📄 SRT mentése', style: TextStyle(color: Color(0xFFE8E8F0))),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      _buildPrimaryButton('🔥  Égetés a videóba', _burnSubtitles),
    ]);
  }

  Widget _buildResultCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0x144AF7A0), Color(0x147C6AF7)],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x4D4AF7A0)),
      ),
      child: Column(children: [
        const Text('✅ Kész!', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Color(0xFF4AF7A0))),
        const SizedBox(height: 6),
        const Text('A feliratozott videó letöltve a telefonra.', style: TextStyle(color: Color(0xFF6B6B8A), fontSize: 13)),
        const SizedBox(height: 16),
        SizedBox(width: double.infinity, child: ElevatedButton(
          onPressed: () => OpenFile.open(_resultVideoPath),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF4AF7A0),
            foregroundColor: const Color(0xFF0A0F0A),
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text('▶  Videó megnyitása', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
        )),
        const SizedBox(height: 10),
        SizedBox(width: double.infinity, child: OutlinedButton(
          onPressed: () => setState(() {
            _state = AppState.idle;
            _selectedFile = null;
            _resultVideoPath = null;
            _srtContent = "";
          }),
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: Color(0xFF2A2A3A)),
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text('🔄  Új videó', style: TextStyle(color: Color(0xFFE8E8F0))),
        )),
      ]),
    );
  }

  Widget _buildErrorCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0x1AF76A8A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x4DF76A8A)),
      ),
      child: Text('❌ $_errorMsg', style: const TextStyle(color: Color(0xFFF76A8A), fontSize: 13)),
    );
  }

  Widget _buildPrimaryButton(String label, VoidCallback? onPressed) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF7C6AF7),
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          disabledBackgroundColor: const Color(0xFF2A2A3A),
        ),
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
      ),
    );
  }
}
