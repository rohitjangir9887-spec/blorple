import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/utils/url_validator.dart';
import '../../../../core/utils/markdown_handlers.dart';
import '../../../../design_system/components/glass_app_bar.dart';
import '../../../../services/external_navigation_service.dart';

class Docs extends StatefulWidget {
  const Docs({super.key});

  @override
  State<Docs> createState() => _DocsState();
}

class _DocsState extends State<Docs> with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _openExternalLink(String url) async {
    if (!UrlValidator.isSecureUrlString(url)) return;
    final uri = Uri.parse(url);
    try {
      await ExternalNavigationService().openHttpUrl(
        uri,
        trigger: 'in_app_documentation_link',
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    // File Overview:
    // - Purpose: Fullscreen documentation view duplicating the app bar docs tabs.
    // - Backend Migration: Replace hardcoded markdown with backend-served
    //   documentation sources.
    const termuxDocs = '''
# Termux Setup Guide

## What Termux Is
Termux provides an Android terminal and Linux package environment without requiring root. It is an advanced, separately maintained app; Blorple does not install, update, or control it.

## Install from an Official Source

- Use the [Termux F-Droid listing](https://f-droid.org/packages/com.termux/) or [official GitHub releases](https://github.com/termux/termux-app/releases).
- Follow the current release notes instead of an APK filename copied from this guide.
- Install Termux and every Termux plugin from the same source. Their signing keys differ across sources and mixed installations are incompatible.
- Android 7 or newer is required for current package support.

## Initial Setup

Update the package index after installation:

```bash
pkg update
pkg upgrade
```

Only request shared-storage access if you need it:

```bash
termux-setup-storage
```

This grants Termux access to shared device storage; it is not required merely to connect Blorple to a server.

## Useful Commands

- Install a package: `pkg install <package-name>`
- Search packages: `pkg search <query>`
- Update installed packages: `pkg upgrade`
- Check storage: `df -h`
- Change mirrors if repository access fails: `termux-change-repo`

## Network note

Local on-device models can work without internet. Cloud inference requires a compatible provider and an internet connection.

## More Information

- [Official Termux app repository](https://github.com/termux/termux-app)
- [Termux packages repository](https://github.com/termux/termux-packages)
''';

    const nimDocs = '''
# Connect NVIDIA NIM

1. Open **Set up a model > NVIDIA NIM**.
2. Enter an NVIDIA key and select **Save & load models**.
3. Pick **NVIDIA NIM · Auto** or choose a supported chat model.

The catalog does not validate access to every model. Send a test chat to verify the key.
NIM is a cloud provider. Strict Offline blocks requests to NVIDIA.
The app may send your prompt and attachments only when you use the provider.

- [NVIDIA model catalog](https://build.nvidia.com/models)
- [NVIDIA LLM API reference](https://docs.api.nvidia.com/nim/reference/llm-apis)
''';

    final theme = Theme.of(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        // Use GoRouter's pop method instead of Navigator.pop to avoid stack issues
        if (GoRouter.of(context).canPop()) {
          context.pop();
        } else {
          // If we can't pop, go to the settings screen directly
          context.go('/settings');
        }
      },
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: LiquidGlassDetachedAppBar(
          title: 'Documentation',
          onBack: () {
            // Use GoRouter's pop method instead of Navigator.pop to avoid stack issues
            if (GoRouter.of(context).canPop()) {
              context.pop();
            } else {
              // If we can't pop, go to the settings screen directly
              context.go('/settings');
            }
          },
        ),
        body: Column(
          children: [
            SizedBox(height: LiquidGlassDetachedAppBar.bodyInset(context)),
            TabBar(
              controller: _tabController,
              labelColor: theme.colorScheme.primary,
              unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
              indicatorColor: theme.colorScheme.primary,
              tabs: const [
                Tab(text: 'Termux'),
                Tab(text: 'NVIDIA NIM'),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildMarkdownTab(termuxDocs),
                  _buildMarkdownTab(nimDocs),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMarkdownTab(String content) {
    final theme = Theme.of(context);
    return Markdown(
      data: content,
      selectable: true,
      padding: const EdgeInsets.all(16),
      // ignore: deprecated_member_use
      imageBuilder: MarkdownHandlers.imageBuilder,
      styleSheet: MarkdownStyleSheet(
        h1: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.bold,
          color: theme.colorScheme.onSurface,
        ),
        h2: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.bold,
          color: theme.colorScheme.onSurface,
        ),
        h3: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: theme.colorScheme.onSurface,
        ),
        code: TextStyle(
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          color: theme.colorScheme.primary,
          fontSize: 14,
          fontFamily: 'monospace',
        ),
        codeblockDecoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        blockquote: TextStyle(
          color: theme.colorScheme.onSurfaceVariant,
          fontSize: 16,
          fontStyle: FontStyle.italic,
        ),
        listBullet: TextStyle(color: theme.colorScheme.primary, fontSize: 16),
        p: TextStyle(color: theme.colorScheme.onSurface),
      ),
      onTapLink: (text, url, title) {
        if (url != null) _openExternalLink(url);
      },
    );
  }
}
