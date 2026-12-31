// Server diagnostics and scheduled task overview screen.
// Shows the configured Supabase backend URL, opens server configuration,
// and lists all scheduled master-plan and treatment tasks with completion toggles.
import 'package:flutter/material.dart';

import '../services/hive_repository.dart';
import '../widgets/hive_config_dialog.dart';

/// Displays Supabase server connection status and all scheduled apiary tasks.
class ServerDiagnosticsScreen extends StatelessWidget {
  const ServerDiagnosticsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final repository = HiveRepository.instance;

    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Szerverkapcsolat és Naptár',
          style: TextStyle(color: Colors.amberAccent, fontSize: 18),
        ),
        actions: [
          // Open connection configuration dialog from the app bar.
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.amberAccent),
            onPressed: () {
              showDialog(
                context: context,
                builder: (_) => const HiveSetupDialog(),
              );
            },
          ),
        ],
      ),
      // Rebuild whenever repository URL or scheduled tasks change.
      body: ListenableBuilder(
        listenable: repository,
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Supabase backend connection summary card with quick config trigger.
              Card(
                color: const Color(0xFF1E1E1E),
                child: ListTile(
                  leading: const Icon(
                    Icons.cloud_done,
                    color: Colors.greenAccent,
                  ),
                  title: const Text(
                    'Supabase Adatbázis Forrás',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  subtitle: Text(
                    repository.supabaseUrl.isEmpty
                        ? 'Nincs beállítva URL'
                        : repository.supabaseUrl,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  trailing: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: () {
                      showDialog(
                        context: context,
                        builder: (_) => const HiveSetupDialog(),
                      );
                    },
                    child: const Text('Konfig'),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // Scheduled master-plan and treatment tasks section.
              const Text(
                'Ütemezett Mesterterv és Kezelési Feladatok:',
                style: TextStyle(
                  color: Colors.amberAccent,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              if (repository.scheduledTasks.isEmpty)
                const Text(
                  'Nincs aktív ütemezett feladat.',
                  style: TextStyle(color: Colors.white54),
                )
              else
                // Render each scheduled task with an interactive completion checkbox.
                for (var task in repository.scheduledTasks)
                  Card(
                    color: const Color(0xFF1E1E1E),
                    child: CheckboxListTile(
                      activeColor: Colors.amber,
                      value: task.isCompleted,
                      onChanged: (val) {
                        if (val == true) {
                          repository.completeTask(task.id);
                        } else {
                          task.isCompleted = false;
                          repository.saveHivesBoxesLocally();
                        }
                      },
                      title: Text(
                        '${task.scheduledDate.toIso8601String().split('T').first} - ${task.title}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: Text(
                        'Kaptár: ${task.hiveId}\n${task.description}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }
}
