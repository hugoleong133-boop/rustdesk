import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

/// UU 风格文件传输页（独立实现，走自建 HTTP 服务，不依赖 RustDesk 传输内核）
class UuFilePage extends StatefulWidget {
  const UuFilePage({
    super.key,
    this.baseUrl = 'https://windows.tailcddd89.ts.net:8443',
    this.pin = '338599',
    this.defaultPath = r'D:\Data\遠程文件',
  });

  final String baseUrl;
  final String pin;
  final String defaultPath;

  @override
  State<UuFilePage> createState() => _UuFilePageState();
}

class _UuFilePageState extends State<UuFilePage> {
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..badCertificateCallback = ((cert, host, port) => true);
  String? _cookie;
  late final TextEditingController _pathCtrl =
      TextEditingController(text: widget.defaultPath);

  final List<_Item> _sent = [];
  final List<_Item> _recv = [];
  final List<_Item> _progress = [];
  List<String> _dirs = [];
  List<String> _files = [];
  String? _err;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await _auth();
    await _list();
  }

  Future<void> _auth() async {
    try {
      final uri = Uri.parse('${widget.baseUrl}/files?k=${widget.pin}');
      final req = await _client.getUrl(uri);
      final resp = await req.close();
      final sc = resp.headers['set-cookie'];
      if (sc != null && sc.isNotEmpty) {
        _cookie = sc.first.split(';').first;
      }
      await resp.drain<void>();
    } catch (e) {
      if (mounted) setState(() => _err = '认证失败: $e');
    }
  }

  Map<String, String> get _headers => {
        if (_cookie != null) 'cookie': _cookie!,
      };

  Future<void> _list() async {
    try {
      final p = _pathCtrl.text.trim();
      final uri = Uri.parse(
          '${widget.baseUrl}/fs/list?path=${Uri.encodeComponent(p)}&k=${widget.pin}');
      final req = await _client.getUrl(uri);
      req.headers.add('cookie', _cookie ?? '');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final j = jsonDecode(body) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _err = j['error']?.toString();
          _dirs = (j['dirs'] as List?)?.cast<String>() ?? [];
          _files = (j['files'] as List?)?.cast<String>() ?? [];
        });
      }
    } catch (e) {
      if (mounted) setState(() => _err = '列目录失败: $e');
    }
  }

  String _join(String dir, String name) {
    final d = dir.endsWith('\\') || dir.endsWith('/') ? dir : '$dir\\';
    return '$d$name';
  }

  Future<void> _pickMedia() async {
    try {
      final imgs = await ImagePicker().pickMultipleMedia();
      if (imgs.isEmpty) return;
      for (final x in imgs) {
        final bytes = await x.readAsBytes();
        final name = x.name.isNotEmpty ? x.name : 'photo_${DateTime.now().millisecondsSinceEpoch}.jpg';
        await _put(name, bytes);
      }
      return;
    } catch (_) {}
    await _pick(true);
  }

  Future<void> _pick(bool media) async {
    final res = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      withData: true,
      type: media ? FileType.custom : FileType.any,
      allowedExtensions: media
          ? const ['jpg','jpeg','png','gif','heic','heif','webp','bmp','mp4','mov','m4v','avi','mkv','3gp']
          : null,
    );
    if (res == null) return;
    for (final f in res.files) {
      final bytes = f.bytes ??
          (f.path != null ? await File(f.path!).readAsBytes() : null);
      if (bytes == null) continue;
      await _put(f.name, bytes);
    }
  }

  Future<void> _put(String name, List<int> bytes) async {
    final p = _pathCtrl.text.trim();
    final item = _Item(name, bytes.length);
    setState(() => _progress.add(item));
    try {
      final uri = Uri.parse('${widget.baseUrl}/put?path=${Uri.encodeComponent(p)}&name=${Uri.encodeComponent(name)}&k=${widget.pin}');
      final req = await _client.postUrl(uri);
      req.headers.add('cookie', _cookie ?? '');
      req.headers.contentType = ContentType.binary;
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final j = jsonDecode(body) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _progress.remove(item);
          if (j['ok'] == true) {
            _recv.add(item);
          } else {
            _err = j['error']?.toString();
          }
        });
      }
      await _list();
    } catch (e) {
      if (mounted) {
        setState(() {
          _progress.remove(item);
          _err = '上传失败: $e';
        });
      }
    }
  }

  Future<void> _download(String name) async {
    try {
      final p = _pathCtrl.text.trim();
      final full = _join(p, name);
      final uri = Uri.parse(
          '${widget.baseUrl}/get?path=${Uri.encodeComponent(full)}&k=${widget.pin}');
      final req = await _client.getUrl(uri);
      req.headers.add('cookie', _cookie ?? '');
      final resp = await req.close();
      if (resp.statusCode != 200) throw 'HTTP ${resp.statusCode}';
      final bytes = await resp.expand((x) => x).toList();
      final dir = await getApplicationDocumentsDirectory();
      final out = File('${dir.path}/$name');
      await out.writeAsBytes(bytes);
      if (mounted) {
        setState(() => _sent.add(_Item(name, bytes.length)));
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已保存到: ${out.path}')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('下载失败: $e')));
      }
    }
  }

  String _fmt(int n) {
    if (n < 1024) return '$n B';
    if (n < 1048576) return '${(n / 1024).toStringAsFixed(1)} KB';
    return '${(n / 1048576).toStringAsFixed(1)} MB';
  }

  Widget _action(String emoji, String label, Color c, VoidCallback tap) {
    return InkWell(
      onTap: tap,
      child: SizedBox(
        width: 104,
        child: Column(children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Text(emoji, style: const TextStyle(fontSize: 28)),
          ),
          const SizedBox(height: 8),
          Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.black87)),
        ]),
      ),
    );
  }

  Widget _section(String title, List<_Item> items, {VoidCallback? clear}) {
    return Container(
      color: Colors.white,
      margin: const EdgeInsets.only(top: 10),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            Text('$title (${items.length})',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            const Spacer(),
            if (clear != null)
              TextButton(onPressed: clear, child: const Text('清空记录')),
          ]),
        ),
        if (items.isEmpty)
          const Padding(
              padding: EdgeInsets.only(bottom: 14),
              child: Text('暂无', style: TextStyle(color: Colors.grey)))
        else
          ...items.map((it) => ListTile(
                dense: true,
                leading: const Icon(Icons.insert_drive_file, color: Colors.blue),
                title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Text(_fmt(it.size),
                    style: const TextStyle(color: Colors.grey, fontSize: 12)),
              )),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF2F3F5),
      appBar: AppBar(title: const Text('文件传输'), elevation: 0),
      body: ListView(children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _pathCtrl,
                decoration: const InputDecoration(
                  labelText: '目标路径',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(onPressed: _list, child: const Text('查看')),
          ]),
        ),
        Container(
          color: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 18),
          margin: const EdgeInsets.only(top: 1),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _action('📷', '发送照片 & 视频', const Color(0xFFFF7A59),
                  () => _pickMedia()),
              _action('📁', '发送文件', const Color(0xFF3AA0FF), () => _pick(false)),
              _action('⬇️', '从电脑下载\n文件到手机', const Color(0xFF5B6BFF),
                  () => _showRemoteList()),
            ],
          ),
        ),
        if (_err != null)
          Padding(
            padding: const EdgeInsets.all(10),
            child: Text('错误: $_err', style: const TextStyle(color: Colors.red)),
          ),
        _section('传输中', _progress),
        _section('已接收', _recv, clear: () => setState(_recv.clear)),
        _section('已发送', _sent, clear: () => setState(_sent.clear)),
        Container(
          color: Colors.white,
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('电脑上的文件（点击下载）',
                    style: TextStyle(fontWeight: FontWeight.bold))),
            ..._dirs.map((d) => ListTile(
                  dense: true,
                  leading: const Icon(Icons.folder, color: Colors.amber),
                  title: Text(d),
                  onTap: () {
                    setState(() =>
                        _pathCtrl.text = _join(_pathCtrl.text.trim(), d));
                    _list();
                  },
                )),
            ..._files.map((f) => ListTile(
                  dense: true,
                  leading: const Icon(Icons.description, color: Colors.blueGrey),
                  title: Text(f, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.download, color: Colors.blue),
                  onTap: () => _download(f),
                )),
            if (_dirs.isEmpty && _files.isEmpty)
              const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text('空目录', style: TextStyle(color: Colors.grey))),
          ]),
        ),
        const SizedBox(height: 24),
      ]),
    );
  }

  void _showRemoteList() {
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('下方「电脑上的文件」中点击文件即可下载')));
    _list();
  }
}

class _Item {
  _Item(this.name, this.size);
  final String name;
  final int size;
}
