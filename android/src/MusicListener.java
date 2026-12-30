package local.netease.probe;

import android.service.notification.NotificationListenerService;

/**
 * This component identifies the optional media-session grant to Android.
 * All notification types are disabled in the manifest. No notification
 * callbacks are implemented and no active notifications are requested.
 */
public final class MusicListener extends NotificationListenerService {}
