import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/supabase_service.dart';
import '../../models/robot_state_model.dart';

/// Siber Ofis & PC Guc (Wake-on-LAN) + Offline/Online Gorev Kuyrugu Paneli
class PcPowerSection extends StatefulWidget {
  final bool showHeader;

  const PcPowerSection({super.key, this.showHeader = false});

  @override
  State<PcPowerSection> createState() => _PcPowerSectionState();
}

class _PcPowerSectionState extends State<PcPowerSection> {
  final TextEditingController _taskCtrl = TextEditingController();
  bool _sendingTask = false;
  bool _sendingWol = false;
  String? _feedbackMsg;
  bool _feedbackOk = true;

  @override
  void dispose() {
    _taskCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleWakePc(SupabaseService service) async {
    setState(() => _sendingWol = true);
    final res = await service.wakePc();
    if (!mounted) return;
    setState(() {
      _sendingWol = false;
      _feedbackOk = res['ok'] == true;
      _feedbackMsg = res['message']?.toString();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_feedbackMsg ?? 'Wake-on-LAN işlemi tamamlandı.'),
        backgroundColor: _feedbackOk ? const Color(0xFF0E7490) : Colors.redAccent,
      ),
    );
  }

  Future<void> _handleSubmitTask(SupabaseService service) async {
    final text = _taskCtrl.text.trim();
    if (text.isEmpty) return;

    setState(() => _sendingTask = true);
    final res = await service.sendPcCommandDetailed(text);
    if (!mounted) return;
    final ok = res['ok'] == true;
    final msg = res['message']?.toString() ?? (ok ? 'Görev iletildi.' : 'Görev gönderilemedi.');
    if (ok) _taskCtrl.clear();

    setState(() {
      _sendingTask = false;
      _feedbackOk = ok;
      _feedbackMsg = msg;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: ok ? const Color(0xFF0E7490) : Colors.redAccent,
      ),
    );
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'done':
        return Colors.greenAccent;
      case 'received':
      case 'running':
        return const Color(0xFF00E5FF);
      case 'rejected':
      case 'failed':
        return Colors.redAccent;
      default:
        return Colors.amberAccent;
    }
  }

  String _statusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'done':
        return 'Tamamlandı';
      case 'received':
      case 'running':
        return 'Çalışıyor';
      case 'rejected':
      case 'failed':
        return 'Reddedildi / Hata';
      default:
        return 'Kuyrukta';
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<SupabaseService>();
    final RobotStateModel? state = service.robotState;
    final isOnline = service.isPcOnline;
    final pcMac = service.pcMac;
    final pcName = service.pcName;
    final commands = service.pcCommands;
    final autoWake = state?.autoWakePc ?? false;
    final pendingCount = commands
        .where((c) => (c['status']?.toString().toLowerCase() ?? 'pending') == 'pending')
        .length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showHeader) ...[
          Row(
            children: [
              const Icon(Icons.desktop_windows, color: Color(0xFF2196F3)),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'PC Güç (WoL) & Görev Kuyruğu',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close, size: 20),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],

        // PC Durum + MAC + WoL Butonu
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: (isOnline ? Colors.cyanAccent : Colors.blueGrey).withAlpha(20),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: (isOnline ? Colors.cyanAccent : Colors.white24).withAlpha(110),
            ),
          ),
          child: Row(
            children: [
              Icon(
                isOnline ? Icons.computer : Icons.power_settings_new,
                color: isOnline ? Colors.cyanAccent : Colors.amberAccent,
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isOnline
                          ? '${pcName.isNotEmpty ? pcName : "PC"} • Çevrimiçi'
                          : '${pcName.isNotEmpty ? pcName : "PC"} • Kapalı / Uykuda',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: isOnline ? Colors.cyanAccent : Colors.amberAccent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      pcMac.isNotEmpty
                          ? 'WoL MAC: $pcMac${service.pcLanHost.isNotEmpty ? " • ${service.pcLanHost}" : ""}'
                          : 'MAC henüz kaydedilmedi (PC ajanını bir kez açın)',
                      style: const TextStyle(fontSize: 11, color: Colors.white70),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: _sendingWol ? null : () => _handleWakePc(service),
                icon: _sendingWol
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.power_settings_new, size: 16),
                label: const Text('Uyandır', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amberAccent,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),

        // Otomatik Uyandirma Anahtari
        Container(
          decoration: BoxDecoration(
            color: const Color(0xFF131A26),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
          ),
          child: SwitchListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            title: const Text(
              'Görev gelince kapalı PC\'yi otomatik uyandır',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            subtitle: const Text(
              'PC kapalıyken görev verilirse robot/mobil yerel ağdan WoL sinyali yollar.',
              style: TextStyle(fontSize: 10, color: Colors.white60),
            ),
            value: autoWake,
            activeColor: const Color(0xFF2196F3),
            onChanged: (v) => service.setAutoWakePc(v),
          ),
        ),
        const SizedBox(height: 10),

        // Offline / Online Gorev Birakma Kutusu
        TextField(
          controller: _taskCtrl,
          maxLength: 240,
          maxLines: 2,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => _handleSubmitTask(service),
          decoration: InputDecoration(
            counterText: '',
            hintText: isOnline
                ? 'PC\'ye görev ver (Örn: İndirilenlerdeki PDF\'leri özetle)'
                : 'PC kapalı! Kuyruğa görev bırak — açılınca otomatik çalışsın...',
            hintStyle: const TextStyle(fontSize: 12, color: Colors.white54),
            filled: true,
            fillColor: const Color(0xFF131A26),
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Colors.white12),
            ),
            suffixIcon: IconButton(
              onPressed: _sendingTask ? null : () => _handleSubmitTask(service),
              icon: _sendingTask
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send, color: Color(0xFF00E5FF)),
              tooltip: 'Gönder / Kuyruğa Ekle',
            ),
          ),
        ),

        if (_feedbackMsg != null && _feedbackMsg!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            _feedbackMsg!,
            style: TextStyle(
              fontSize: 11,
              color: _feedbackOk ? Colors.cyanAccent : Colors.redAccent,
            ),
          ),
        ],

        const SizedBox(height: 10),

        // Kuyruktaki & Son PC Gorevleri
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              pendingCount > 0
                  ? 'PC Görev Kuyruğu ($pendingCount bekliyor)'
                  : 'Son PC Görevleri',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white70),
            ),
            IconButton(
              icon: service.isPcCommandsLoading
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 16, color: Colors.white60),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () => service.fetchPcCommands(),
              tooltip: 'Kuyruğu Yenile',
            ),
          ],
        ),
        const SizedBox(height: 6),

        if (commands.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'Kuyrukta bekleyen veya yakın zamanda çalışmış PC görevi yok.',
              style: TextStyle(fontSize: 11, color: Colors.white54),
            ),
          )
        else
          ...commands.take(6).map((cmd) {
            final id = cmd['id']?.toString() ?? '';
            final status = cmd['status']?.toString() ?? 'pending';
            final utt = cmd['utterance']?.toString() ?? '';
            final res = cmd['result']?.toString() ?? '';
            final err = cmd['error']?.toString() ?? '';
            final sColor = _statusColor(status);
            final isPending = status.toLowerCase() == 'pending';

            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF0E1420),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: sColor.withAlpha(70)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    margin: const EdgeInsets.only(top: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: sColor.withAlpha(30),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      _statusLabel(status),
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: sColor),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          utt,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, color: Colors.white),
                        ),
                        if (res.isNotEmpty || err.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            err.isNotEmpty ? err : res,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: err.isNotEmpty ? Colors.redAccent : Colors.white60,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (isPending && id.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.close, size: 15, color: Colors.white54),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      tooltip: 'Kuyruktan İptal Et',
                      onPressed: () => service.cancelPcCommand(id),
                    ),
                ],
              ),
            );
          }),
      ],
    );
  }
}
