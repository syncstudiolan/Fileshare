import 'package:flutter/material.dart';
import 'app_top_notice.dart';
import 'personal_cloud.dart';

class MasterAdminPage extends StatefulWidget {
  const MasterAdminPage({super.key});
  @override
  State<MasterAdminPage> createState() => _MasterAdminPageState();
}

class _MasterAdminPageState extends State<MasterAdminPage> {
  List<ManagedCloudUser> _users = const [];
  bool _loading = true;
  String? _error;
  String _filter = 'all';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PersonalCloud.instance.adminListUsers();
      if (mounted) {
        setState(() {
          _users = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Bad state: ', '');
          _loading = false;
        });
      }
    }
  }

  String _fmtMb(int bytes) {
    if (bytes < 0) return 'Unlimited';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _fmtExpiry(int? ms, String plan) {
    if (plan == 'lifetime' || plan == 'unlimited' || ms == null) {
      return plan == 'unlimited' ? 'Unlimited' : 'Lifetime';
    }
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<void> _openCreateClientDialog() async {
    final nameCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final priceCtrl = TextEditingController(text: '0');
    final quotaCtrl = TextEditingController(text: '200');
    var plan = 'monthly';
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Create Client Account'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Client Name'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email Address'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password (6+ chars)'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: plan,
                  decoration: const InputDecoration(labelText: 'License Plan'),
                  items: const [
                    DropdownMenuItem(value: 'monthly', child: Text('1 Month')),
                    DropdownMenuItem(value: 'yearly', child: Text('1 Year')),
                    DropdownMenuItem(value: 'lifetime', child: Text('Lifetime')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => plan = v);
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: priceCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'License Price (₹)'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: quotaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Daily Limit (MB)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create & Activate')),
          ],
        ),
      ),
    );
    if (created != true || !mounted) return;
    try {
      final mb = (int.tryParse(quotaCtrl.text.trim()) ?? 200).clamp(1, 102400);
      final price = int.tryParse(priceCtrl.text.trim()) ?? 0;
      await PersonalCloud.instance.adminCreateUser(
        email: emailCtrl.text,
        password: passCtrl.text,
        name: nameCtrl.text,
        licensePlan: plan,
        licensePrice: price,
        dailyQuotaBytes: mb * 1024 * 1024,
      );
      if (mounted) FileShareTopNotice.show(context, 'Client ${emailCtrl.text.trim()} created');
      await _load();
    } catch (e) {
      if (mounted) FileShareTopNotice.show(context, e.toString().replaceFirst('Bad state: ', ''));
    }
  }

  Future<void> _openLicenseDialog(ManagedCloudUser user, {required bool isApprove}) async {
    var plan = user.licensePlan == 'unlimited' ? 'monthly' : user.licensePlan;
    final priceCtrl = TextEditingController(text: user.licensePrice.toString());
    final quotaMb = user.dailyQuotaBytes > 0
        ? (user.dailyQuotaBytes / (1024 * 1024)).round()
        : 200;
    final quotaCtrl = TextEditingController(text: quotaMb.toString());
    var renew = isApprove;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(isApprove ? 'Approve ${user.email}' : 'Edit ${user.email}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: ['monthly', 'yearly', 'lifetime'].contains(plan)
                      ? plan
                      : 'monthly',
                  decoration: const InputDecoration(labelText: 'License Plan'),
                  items: const [
                    DropdownMenuItem(value: 'monthly', child: Text('1 Month')),
                    DropdownMenuItem(value: 'yearly', child: Text('1 Year')),
                    DropdownMenuItem(value: 'lifetime', child: Text('Lifetime')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => plan = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: priceCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'License Price (₹)',
                    prefixIcon: Icon(Icons.currency_rupee_rounded),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: quotaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Daily Cloud Limit (MB)',
                    helperText: 'Default 200 MB / 24h (QR + Cloud Transfer)',
                    prefixIcon: Icon(Icons.data_usage_rounded),
                  ),
                ),
                if (!isApprove) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: renew,
                    onChanged: (v) => setDialogState(() => renew = v ?? false),
                    title: const Text('Reset license validity from today'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(isApprove ? 'Approve & Activate' : 'Save Changes'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final price = int.tryParse(priceCtrl.text.trim()) ?? 0;
    final mb = (int.tryParse(quotaCtrl.text.trim()) ?? 200).clamp(1, 102400);
    final quotaBytes = mb * 1024 * 1024;
    try {
      if (isApprove) {
        await PersonalCloud.instance.adminApproveUser(
          user.id,
          licensePlan: plan,
          licensePrice: price,
          dailyQuotaBytes: quotaBytes,
        );
        if (mounted) FileShareTopNotice.show(context, '${user.email} approved ($mb MB/day)');
      } else {
        await PersonalCloud.instance.adminUpdateUser(
          user.id,
          licensePlan: plan,
          licensePrice: price,
          dailyQuotaBytes: quotaBytes,
          renewLicense: renew,
        );
        if (mounted) FileShareTopNotice.show(context, '${user.email} updated');
      }
      await _load();
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, e.toString().replaceFirst('Bad state: ', ''));
      }
    }
  }

  Future<void> _setStatus(ManagedCloudUser user, String status) async {
    try {
      if (status == 'deleted') {
        await PersonalCloud.instance.adminDeleteUser(user.id);
      } else {
        await PersonalCloud.instance.adminUpdateUser(user.id, status: status);
      }
      if (mounted) FileShareTopNotice.show(context, '${user.email} -> $status');
      await _load();
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, e.toString().replaceFirst('Bad state: ', ''));
      }
    }
  }

  Future<void> _resetUsage(ManagedCloudUser user) async {
    try {
      await PersonalCloud.instance.adminUpdateUser(user.id, resetUsage: true);
      if (mounted) FileShareTopNotice.show(context, '24h usage reset for ${user.email}');
      await _load();
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, e.toString().replaceFirst('Bad state: ', ''));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingCount = _users.where((u) => u.status == 'pending').length;
    final visible = _users.where((u) {
      if (u.role == 'master_admin') return false;
      if (_filter == 'pending') return u.status == 'pending';
      if (_filter == 'active') return u.status == 'active';
      if (_filter == 'deactivated') return u.status == 'deactivated';
      return u.status != 'deleted';
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Master Admin Console'),
        actions: [
          FilledButton.icon(
            onPressed: _openCreateClientDialog,
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
            label: const Text('Create Client'),
          ),
          const SizedBox(width: 8),
          IconButton(
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh Users',
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('All Active/Pending'),
                  selected: _filter == 'all',
                  onSelected: (_) => setState(() => _filter = 'all'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text('Pending ($pendingCount)'),
                  selected: _filter == 'pending',
                  onSelected: (_) => setState(() => _filter = 'pending'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Active'),
                  selected: _filter == 'active',
                  onSelected: (_) => setState(() => _filter = 'active'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Deactivated'),
                  selected: _filter == 'deactivated',
                  onSelected: (_) => setState(() => _filter = 'deactivated'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(_error!, textAlign: TextAlign.center),
                        ),
                      )
                    : visible.isEmpty
                        ? const Center(child: Text('No users in this view.'))
                        : ListView.separated(
                            padding: const EdgeInsets.all(16),
                            itemCount: visible.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 10),
                            itemBuilder: (_, i) {
                              final u = visible[i];
                              final ratio = u.dailyQuotaBytes > 0
                                  ? (u.totalUsedBytes / u.dailyQuotaBytes).clamp(0.0, 1.0)
                                  : 0.0;
                              return Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  u.name.isNotEmpty ? '${u.name} (${u.email})' : u.email,
                                                  style: const TextStyle(fontWeight: FontWeight.w700),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  'Status: ${u.status.toUpperCase()} • '
                                                  'Plan: ${u.licensePlan} (₹${u.licensePrice}) • '
                                                  'Expires: ${_fmtExpiry(u.licenseExpiresAt, u.licensePlan)}',
                                                  style: Theme.of(context).textTheme.bodySmall,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      LinearProgressIndicator(value: ratio),
                                      const SizedBox(height: 6),
                                      Text(
                                        '24h Usage: ${_fmtMb(u.totalUsedBytes)} / ${_fmtMb(u.dailyQuotaBytes)} '
                                        '(QR: ${_fmtMb(u.qrUsedBytes)} • Cloud: ${_fmtMb(u.transferUsedBytes)})',
                                        style: Theme.of(context).textTheme.bodySmall,
                                      ),
                                      const SizedBox(height: 10),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: [
                                          if (u.status == 'pending')
                                            FilledButton.icon(
                                              onPressed: () => _openLicenseDialog(u, isApprove: true),
                                              icon: const Icon(Icons.check_circle_outline, size: 18),
                                              label: const Text('Approve'),
                                            ),
                                          if (u.status != 'pending')
                                            OutlinedButton.icon(
                                              onPressed: () => _openLicenseDialog(u, isApprove: false),
                                              icon: const Icon(Icons.tune_rounded, size: 18),
                                              label: const Text('Edit Quota / License'),
                                            ),
                                          if (u.status == 'active')
                                            OutlinedButton(
                                              onPressed: () => _setStatus(u, 'deactivated'),
                                              child: const Text('Deactivate'),
                                            ),
                                          if (u.status == 'deactivated')
                                            FilledButton.tonal(
                                              onPressed: () => _setStatus(u, 'active'),
                                              child: const Text('Activate'),
                                            ),
                                          if (u.totalUsedBytes > 0)
                                            TextButton(
                                              onPressed: () => _resetUsage(u),
                                              child: const Text('Reset 24h Usage'),
                                            ),
                                          TextButton(
                                            onPressed: () => _setStatus(u, 'deleted'),
                                            style: TextButton.styleFrom(
                                              foregroundColor: Theme.of(context).colorScheme.error,
                                            ),
                                            child: const Text('Delete'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
