import 'package:flutter/material.dart';

import 'api.dart';
import 'list_page.dart';

/// Who may change the server's settings. For admins.
class UsersPage extends StatelessWidget {
  const UsersPage({super.key, required this.api, required this.me});

  final Api api;
  final String me;

  @override
  Widget build(BuildContext context) => ListPage(
    title: 'Users',
    load: api.users,
    build: (context, users, run) => [
      const Text(
        'Admins can change the server’s settings, and who is an admin.',
      ),
      const SizedBox(height: 8),
      for (final u in users)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(u.username),
          subtitle: Text(
            [
              u.admin ? 'Admin' : 'Not an admin',
              if (u.username == me) 'you',
            ].join(' · '),
          ),
          value: u.admin,
          // The server doesn't let admins remove themselves.
          onChanged: u.admin && u.username == me
              ? null
              : (on) => run(() => api.setAdmin(u.username, on)),
        ),
    ],
  );
}
