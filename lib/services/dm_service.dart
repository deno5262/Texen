import 'package:supabase_flutter/supabase_flutter.dart';

final _db = Supabase.instance.client;

/// Sends a text message straight into the 1-to-1 inbox with [otherId] (used by note and story replies).
Future<String> sendDm(String otherId, String text, {String kind = 'text', Map<String, dynamic>? extra}) async {
  final conv = await _db.rpc('get_or_create_dm', params: {'other': otherId}) as String;
  await sendToConversation(conv, text, kind: kind, extra: extra);
  return conv;
}

Future<void> sendToConversation(String convId, String text, {String kind = 'text', Map<String, dynamic>? extra}) async {
  final me = _db.auth.currentUser!.id;
  final row = await _db
      .from('messages')
      .insert({'conversation_id': convId, 'sender_id': me, 'kind': kind, 'body': text, ...?extra})
      .select()
      .single();
  _db.functions.invoke('send-push', body: {'message_id': row['id']}).catchError((_) => FunctionResponse(status: 0));
}
