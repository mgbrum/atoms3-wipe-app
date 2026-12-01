import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const MasterKeyApp());
}

class MasterKeyApp extends StatelessWidget {
  const MasterKeyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Master_Key',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF2563EB),
          secondary: Color(0xFF38BDF8),
        ),
      ),
      home: const ConsoleHomePage(),
    );
  }
}

enum StatusGitLog {
  aguardando,
  enviando,
  gravado,
  falha,
}

class ConsoleHomePage extends StatefulWidget {
  const ConsoleHomePage({super.key});

  @override
  State<ConsoleHomePage> createState() => _ConsoleHomePageState();
}

class _ConsoleHomePageState extends State<ConsoleHomePage> {
  static const String serviceUuid = "6e400001-b5a3-f393-e0a9-e50e24dcca9e";
  static const String rxCharUuid  = "6e400002-b5a3-f393-e0a9-e50e24dcca9e";
  static const String txCharUuid  = "6e400003-b5a3-f393-e0a9-e50e24dcca9e";

  BluetoothDevice? connectedDevice;
  BluetoothCharacteristic? rxCharacteristic;
  BluetoothCharacteristic? txCharacteristic;

  StreamSubscription<List<ScanResult>>? scanSub;
  StreamSubscription<BluetoothConnectionState>? connSub;
  StreamSubscription<List<int>>? notifySub;

  bool isScanning = false;
  bool isConnected = false;

  // Dados da sessao atual de sanitizacao
  final StringBuffer logBuffer = StringBuffer("Aguardando conexao com Master_Key...\n");
  String bufferLinhaAtual = "";
  bool operacaoEmAndamento = false;
  bool logJaEnviadoNestaExecucao = false;
  String? ultimoErroDetectado;
  String? serialDetectadoAuto;

  // Status de gravacao no GitHub
  StatusGitLog statusGit = StatusGitLog.aguardando;
  String mensagemGit = "Aguardando operacao para gravar log no Git";

  // Configuracoes persistentes do GitHub
  String gitOwner = "mgbrum";
  String gitRepo = "master-key-logs";
  String gitBranch = "main";
  String gitToken = "";

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _cmdController = TextEditingController();
  final TextEditingController _serialController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _carregarConfigGit();
  }

  Future<void> _carregarConfigGit() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      gitOwner = prefs.getString('git_owner') ?? "mgbrum";
      gitRepo = prefs.getString('git_repo') ?? "master-key-logs";
      gitBranch = prefs.getString('git_branch') ?? "main";
      gitToken = prefs.getString('git_token') ?? "";
    });
  }

  Future<void> _salvarConfigGit(String owner, String repo, String branch, String token) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('git_owner', owner.trim());
    await prefs.setString('git_repo', repo.trim());
    await prefs.setString('git_branch', branch.trim());
    await prefs.setString('git_token', token.trim());
    setState(() {
      gitOwner = owner.trim();
      gitRepo = repo.trim();
      gitBranch = branch.trim();
      gitToken = token.trim();
    });
  }

  void _abrirConfiguracoesGit() {
    final ownerCtrl = TextEditingController(text: gitOwner);
    final repoCtrl = TextEditingController(text: gitRepo);
    final branchCtrl = TextEditingController(text: gitBranch);
    final tokenCtrl = TextEditingController(text: gitToken);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text("Configurar Repositorio Git", style: TextStyle(color: Colors.white, fontSize: 17)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ownerCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: "Usuario / Owner GitHub", hintText: "mgbrum"),
              ),
              TextField(
                controller: repoCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: "Repositorio de Logs", hintText: "master-key-logs"),
              ),
              TextField(
                controller: branchCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: "Branch", hintText: "main"),
              ),
              TextField(
                controller: tokenCtrl,
                obscureText: true,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: "Token GitHub (PAT)",
                  hintText: "github_pat_...",
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancelar", style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF2563EB), foregroundColor: Colors.white),
            onPressed: () async {
              await _salvarConfigGit(ownerCtrl.text, repoCtrl.text, branchCtrl.text, tokenCtrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
              _adicionarLog("\n[CONFIG] Credenciais Git atualizadas ($gitOwner/$gitRepo).\n", comHora: true);
            },
            child: const Text("Salvar"),
          ),
        ],
      ),
    );
  }

  void _adicionarLog(String texto, {bool comHora = false}) {
    if (!mounted) return;
    setState(() {
      if (comHora) {
        final now = DateTime.now();
        final hora = "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";
        logBuffer.write("[$hora] $texto");
      } else {
        logBuffer.write(texto);
      }
    });

    _analisarStreamParaGatilhos(texto);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  // Monitora linhas recebidas do AtomS3 para capturar serial, erros e fim de operacao
  void _analisarStreamParaGatilhos(String trecho) {
    bufferLinhaAtual += trecho;
    if (!bufferLinhaAtual.contains('\n')) return;

    final linhas = bufferLinhaAtual.split('\n');
    bufferLinhaAtual = linhas.removeLast();

    for (final rawLine in linhas) {
      final linha = rawLine.trim();
      if (linha.isEmpty) continue;

      final lower = linha.toLowerCase();

      // Tenta extrair serial caso apareca na saida do switch (ex: "Serial Number: ABC12345")
      final regexSerial = RegExp(r'(?:serial(?:\s*number)?|s/n)\s*[:=]\s*([a-zA-Z0-9\-]+)', caseSensitive: false);
      final match = regexSerial.firstMatch(linha);
      if (match != null && match.group(1) != null) {
        serialDetectadoAuto = match.group(1)!;
        if (_serialController.text.trim().isEmpty) {
          _serialController.text = serialDetectadoAuto!;
        }
      }

      // Registra mensagens de erro especificas
      if (lower.contains("[falha / erro]") ||
          lower.contains("[erro") ||
          lower.contains("senhas recusadas") ||
          lower.contains("timeout") ||
          lower.contains("sem boot")) {
        ultimoErroDetectado = linha;
      }

      // Detecta conclusao com sucesso
      if (lower.contains("[concluido]") && !logJaEnviadoNestaExecucao) {
        logJaEnviadoNestaExecucao = true;
        operacaoEmAndamento = false;
        _enviarLogAutomaticoGit(sucesso: true);
      }
      // Detecta encerramento por falha/erro
      else if ((lower.contains("[falha / erro]") || lower.contains("[erro critico]") || lower.contains("[abortado]")) &&
          !logJaEnviadoNestaExecucao) {
        logJaEnviadoNestaExecucao = true;
        operacaoEmAndamento = false;
        _enviarLogAutomaticoGit(sucesso: false, erroDetalhe: linha);
      }
    }
  }

  Future<void> _enviarLogAutomaticoGit({required bool sucesso, String? erroDetalhe}) async {
    if (gitToken.isEmpty) {
      setState(() {
        statusGit = StatusGitLog.falha;
        mensagemGit = "Token Git nao configurado (toque na engrenagem)";
      });
      return;
    }

    setState(() {
      statusGit = StatusGitLog.enviando;
      mensagemGit = "Enviando log automaticamente para $gitOwner/$gitRepo...";
    });

    try {
      final agora = DateTime.now();
      final dataFormatada = "${agora.year}-${agora.month.toString().padLeft(2, '0')}-${agora.day.toString().padLeft(2, '0')} "
          "${agora.hour.toString().padLeft(2, '0')}:${agora.minute.toString().padLeft(2, '0')}:${agora.second.toString().padLeft(2, '0')}";
      final dataArquivo = "${agora.year}-${agora.month.toString().padLeft(2, '0')}-${agora.day.toString().padLeft(2, '0')}_"
          "${agora.hour.toString().padLeft(2, '0')}-${agora.minute.toString().padLeft(2, '0')}-${agora.second.toString().padLeft(2, '0')}";

      String serialFinal = _serialController.text.trim();
      if (serialFinal.isEmpty) serialFinal = serialDetectadoAuto ?? "NAO_INFORMADO";
      final serialLimpoArquivo = serialFinal.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');

      final statusTexto = sucesso ? "BEM SUCEDIDO" : "FALHA / ERRO";
      final erroFinal = sucesso ? "Nenhum erro registrado" : (erroDetalhe ?? ultimoErroDetectado ?? "Erro desconhecido durante o processo");

      final conteudoLog = StringBuffer()
        ..writeln("==================================================")
        ..writeln("RELATORIO DE SANITIZACAO - MASTER_KEY")
        ..writeln("==================================================")
        ..writeln("Data/Hora da Limpeza : $dataFormatada")
        ..writeln("Serial do Dispositivo: $serialFinal")
        ..writeln("Resultado            : $statusTexto")
        ..writeln("Registro de Erro     : $erroFinal")
        ..writeln("==================================================")
        ..writeln("\n--- LOG DETALHADO DO CONSOLE ---\n")
        ..writeln(logBuffer.toString());

      final nomeArquivo = "${dataArquivo}_${serialLimpoArquivo}_${sucesso ? 'OK' : 'ERRO'}.txt";
      final caminhoRepo = "logs/$nomeArquivo";
      final url = Uri.parse("https://api.github.com/repos/$gitOwner/$gitRepo/contents/$caminhoRepo");

      final base64Content = base64Encode(utf8.encode(conteudoLog.toString()));

      final response = await http.put(
        url,
        headers: {
          "Authorization": "Bearer $gitToken",
          "Accept": "application/vnd.github+json",
          "Content-Type": "application/json",
        },
        body: jsonEncode({
          "message": "Log Master_Key [$statusTexto] - Serial: $serialFinal ($dataFormatada)",
          "content": base64Content,
          "branch": gitBranch,
        }),
      );

      if (response.statusCode == 201 || response.statusCode == 200) {
        setState(() {
          statusGit = StatusGitLog.gravado;
          mensagemGit = "Log gravado no Git: $nomeArquivo";
        });
      } else {
        setState(() {
          statusGit = StatusGitLog.falha;
          mensagemGit = "Erro Git HTTP ${response.statusCode} (verifique token/repo)";
        });
      }
    } catch (e) {
      setState(() {
        statusGit = StatusGitLog.falha;
        mensagemGit = "Sem internet ao enviar log ao Git";
      });
    }
  }

  Future<bool> _pedirPermissoes() async {
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.location,
    ].request();

    return statuses.values.every((s) => s.isGranted || s.isLimited);
  }

  Future<void> _alternarConexao(bool ligar) async {
    if (!ligar) {
      await _desconectarBLE();
      return;
    }

    final ok = await _pedirPermissoes();
    if (!ok) {
      _adicionarLog("\n[ERRO] Permissoes de Bluetooth/Localizacao negadas.\n", comHora: true);
      return;
    }

    setState(() => isScanning = true);
    _adicionarLog("\nBuscando dispositivo Master_Key / AtomS3...\n", comHora: true);

    await FlutterBluePlus.startScan(
      withServices: [Guid(serviceUuid)],
      timeout: const Duration(seconds: 8),
    );

    scanSub?.cancel();
    scanSub = FlutterBluePlus.scanResults.listen((results) async {
      for (final r in results) {
        final nome = r.advertisementData.advName.isNotEmpty
            ? r.advertisementData.advName
            : r.device.platformName;
        final temServico = r.advertisementData.serviceUuids
            .any((u) => u.toString().toLowerCase() == serviceUuid);

        if (temServico || nome.contains("Master_Key") || nome.contains("AtomS3")) {
          await FlutterBluePlus.stopScan();
          if (mounted) setState(() => isScanning = false);
          await _conectarDispositivo(r.device);
          break;
        }
      }
    });

    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && isScanning && !isConnected) {
        setState(() => isScanning = false);
        _adicionarLog("[AVISO] Dispositivo nao encontrado. Verifique se o hardware esta ligado.\n", comHora: true);
      }
    });
  }

  Future<void> _conectarDispositivo(BluetoothDevice device) async {
    try {
      _adicionarLog("Pareando com ${device.platformName}...\n", comHora: true);
      await device.connect(autoConnect: false);
      connectedDevice = device;

      connSub?.cancel();
      connSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected && mounted) {
          setState(() {
            isConnected = false;
            isScanning = false;
            rxCharacteristic = null;
          });
          _adicionarLog("\n[BLE] Desconectado.\n", comHora: true);
        }
      });

      final services = await device.discoverServices();
      for (final s in services) {
        if (s.uuid.toString().toLowerCase() == serviceUuid) {
          for (final c in s.characteristics) {
            final uuid = c.uuid.toString().toLowerCase();
            if (uuid == rxCharUuid) rxCharacteristic = c;
            if (uuid == txCharUuid) txCharacteristic = c;
          }
        }
      }

      if (txCharacteristic != null) {
        await txCharacteristic!.setNotifyValue(true);
        notifySub?.cancel();
        notifySub = txCharacteristic!.onValueReceived.listen((value) {
          final texto = utf8.decode(value, allowMalformed: true);
          _adicionarLog(texto);
        });
      }

      if (mounted) setState(() => isConnected = true);
      _adicionarLog("Pareado com sucesso!\n", comHora: true);
    } catch (e) {
      if (mounted) setState(() => isConnected = false);
      _adicionarLog("[ERRO BLE] $e\n", comHora: true);
    }
  }

  Future<void> _desconectarBLE() async {
    await FlutterBluePlus.stopScan();
    await connectedDevice?.disconnect();
    if (mounted) {
      setState(() {
        isConnected = false;
        isScanning = false;
      });
    }
  }

  Future<void> _enviarComando(String cmd, {bool iniciaOperacao = false}) async {
    if (rxCharacteristic == null) return;
    if (iniciaOperacao) {
      setState(() {
        operacaoEmAndamento = true;
        logJaEnviadoNestaExecucao = false;
        ultimoErroDetectado = null;
        statusGit = StatusGitLog.aguardando;
        mensagemGit = "Executando... o log sera enviado ao Git ao finalizar";
      });
    }
    try {
      await rxCharacteristic!.write(utf8.encode("$cmd\n"), withoutResponse: false);
      _adicionarLog("\n> Comando enviado: $cmd\n", comHora: true);
    } catch (e) {
      _adicionarLog("\n[ERRO ENVIO] $e\n", comHora: true);
    }
  }

  Future<void> _confirmarWipeReal() async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text("Confirmar Sanitizacao", style: TextStyle(color: Colors.white)),
        content: Text(
          "Iniciar sanitizacao REAL no switch (Serial: ${_serialController.text.trim().isEmpty ? 'Nao informado' : _serialController.text.trim()})? Ao concluir, o log sera gravado automaticamente no GitHub.",
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Cancelar", style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red[700], foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text("Executar Wipe"),
          ),
        ],
      ),
    );

    if (confirmar == true) {
      await _enviarComando("wipe", iniciaOperacao: true);
    }
  }

  @override
  void dispose() {
    scanSub?.cancel();
    connSub?.cancel();
    notifySub?.cancel();
    connectedDevice?.disconnect();
    _scrollController.dispose();
    _cmdController.dispose();
    _serialController.dispose();
    super.dispose();
  }

  Widget _buildStatusGitBar() {
    Color corFundo;
    Color corBorda;
    Color corTexto;
    IconData icone;

    switch (statusGit) {
      case StatusGitLog.enviando:
        corFundo = Colors.amber.withOpacity(0.15);
        corBorda = Colors.amber;
        corTexto = Colors.amberAccent;
        icone = Icons.cloud_upload;
        break;
      case StatusGitLog.gravado:
        corFundo = Colors.green.withOpacity(0.18);
        corBorda = Colors.greenAccent;
        corTexto = Colors.greenAccent;
        icone = Icons.cloud_done;
        break;
      case StatusGitLog.falha:
        corFundo = Colors.red.withOpacity(0.18);
        corBorda = Colors.redAccent;
        corTexto = Colors.redAccent;
        icone = Icons.cloud_off;
        break;
      case StatusGitLog.aguardando:
      default:
        corFundo = const Color(0xFF1E293B);
        corBorda = const Color(0xFF334155);
        corTexto = Colors.white70;
        icone = Icons.cloud_queue;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: corFundo,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: corBorda),
      ),
      child: Row(
        children: [
          Icon(icone, size: 18, color: corTexto),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              mensagemGit,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: corTexto, fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ),
          if (statusGit == StatusGitLog.falha)
            TextButton(
              onPressed: () => _enviarLogAutomaticoGit(
                sucesso: ultimoErroDetectado == null,
                erroDetalhe: ultimoErroDetectado,
              ),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
              ),
              child: const Text("Reenviar", style: TextStyle(color: Colors.white, fontSize: 11)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool chaveLigada = isConnected || isScanning;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        elevation: 1,
        titleSpacing: 12,
        title: const Row(
          children: [
            Icon(Icons.vpn_key_rounded, color: Color(0xFF38BDF8), size: 20),
            SizedBox(width: 6),
            Text(
              "Master_Key",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.white),
            ),
          ],
        ),
        actions: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isConnected ? "Pareado" : (isScanning ? "Buscando" : "Off"),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: isConnected ? Colors.greenAccent : Colors.white70,
                ),
              ),
              Transform.scale(
                scale: 0.82,
                child: Switch(
                  value: chaveLigada,
                  activeColor: Colors.greenAccent,
                  activeTrackColor: Colors.green.withOpacity(0.45),
                  inactiveThumbColor: Colors.grey[400],
                  inactiveTrackColor: Colors.white12,
                  onChanged: (val) => _alternarConexao(val),
                ),
              ),
            ],
          ),
          IconButton(
            icon: Icon(
              Icons.settings,
              color: gitToken.isEmpty ? Colors.amberAccent : Colors.white,
              size: 21,
            ),
            tooltip: "Configurar Token GitHub",
            onPressed: _abrirConfiguracoesGit,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            children: [
              // Campo de Serial do Dispositivo
              TextField(
                controller: _serialController,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.qr_code, size: 18, color: Color(0xFF38BDF8)),
                  hintText: "Serial / Patrimonio do Switch (ex: DM2104-98765)",
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
                  filled: true,
                  fillColor: const Color(0xFF1E293B),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
              const SizedBox(height: 8),
              // Botoes de acao
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: isConnected ? () => _enviarComando("simular", iniciaOperacao: true) : null,
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: const Text("Simular", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.amber[800],
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.white10,
                        disabledForegroundColor: Colors.white38,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: isConnected ? _confirmarWipeReal : null,
                      icon: const Icon(Icons.delete_forever, size: 18),
                      label: const Text("Wipe Real", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red[700],
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.white10,
                        disabledForegroundColor: Colors.white38,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: isConnected ? () => _enviarComando("rearmar") : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF475569),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.white10,
                      disabledForegroundColor: Colors.white38,
                      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                    ),
                    child: const Icon(Icons.refresh, size: 19),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Comando manual
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cmdController,
                      enabled: isConnected,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: "Comando manual (ex: show version)",
                        hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
                        filled: true,
                        fillColor: const Color(0xFF1E293B),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onSubmitted: (val) {
                        if (val.trim().isNotEmpty) {
                          _enviarComando(val.trim());
                          _cmdController.clear();
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: isConnected
                        ? () {
                            final val = _cmdController.text.trim();
                            if (val.isNotEmpty) {
                              _enviarComando(val);
                              _cmdController.clear();
                            }
                          }
                        : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2563EB),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.white10,
                      disabledForegroundColor: Colors.white38,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    ),
                    child: const Text("Enviar", style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Terminal
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF020617),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFF334155)),
                  ),
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    child: SelectableText(
                      logBuffer.toString(),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        color: Color(0xFF38BDF8),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              // Rodape: Limpar + Confirmacao automatica de gravacao no Git
              Row(
                children: [
                  IconButton(
                    onPressed: () => setState(() {
                      logBuffer.clear();
                      ultimoErroDetectado = null;
                      logJaEnviadoNestaExecucao = false;
                      statusGit = StatusGitLog.aguardando;
                      mensagemGit = "Terminal limpo. Aguardando operacao";
                    }),
                    icon: const Icon(Icons.cleaning_services, size: 19, color: Colors.white70),
                    tooltip: "Limpar Terminal",
                  ),
                  Expanded(child: _buildStatusGitBar()),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}