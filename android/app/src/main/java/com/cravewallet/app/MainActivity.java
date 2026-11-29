package com.cravewallet.app;

import android.Manifest;
import android.content.ContentProviderOperation;
import android.content.ContentProviderResult;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.OperationApplicationException;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.os.RemoteException;
import android.provider.CalendarContract;
import android.provider.CalendarContract.Calendars;
import android.provider.CalendarContract.Events;
import android.provider.CalendarContract.Reminders;

import java.util.ArrayList;
import java.util.TimeZone;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterActivity {
    private static final int CALENDAR_PERMISSION_REQUEST = 4201;
    private static final long NO_EVENT = -1;
    private MethodCall pendingCall;
    private MethodChannel.Result pendingResult;

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),
                "com.cravewallet.app/calendar").setMethodCallHandler(this::onCalendarCall);
    }

    private boolean canUseCalendar() {
        return checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED;
    }

    private SharedPreferences calendarEvents() {
        return getSharedPreferences("subscription_calendar_events", MODE_PRIVATE);
    }

    private void onCalendarCall(MethodCall call, MethodChannel.Result result) {
        boolean save = call.method.equals("save");
        if (!save && !call.method.equals("remove")) {
            result.notImplemented();
            return;
        }

        String subscriptionId = call.argument("subscriptionId");
        long eventId = calendarEvents().getLong(subscriptionId, NO_EVENT);
        boolean existingOnly = Boolean.TRUE.equals(call.argument("existingOnly"));
        if (eventId == NO_EVENT && (!save || existingOnly)) {
            result.success(save ? null : true);
            return;
        }

        if (canUseCalendar()) {
            applyCalendarChange(call, result);
        } else if (save && Boolean.TRUE.equals(call.argument("requestPermission"))
                && pendingResult == null) {
            pendingCall = call;
            pendingResult = result;
            requestPermissions(new String[]{Manifest.permission.READ_CALENDAR,
                    Manifest.permission.WRITE_CALENDAR}, CALENDAR_PERMISSION_REQUEST);
        } else {
            result.success(false);
        }
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode != CALENDAR_PERMISSION_REQUEST || pendingResult == null) return;

        MethodCall call = pendingCall;
        MethodChannel.Result result = pendingResult;
        pendingCall = null;
        pendingResult = null;
        if (canUseCalendar()) {
            applyCalendarChange(call, result);
        } else {
            result.success(false);
        }
    }

    private void applyCalendarChange(MethodCall call, MethodChannel.Result result) {
        String subscriptionId = call.argument("subscriptionId");
        try {
            long eventId = calendarEvents().getLong(subscriptionId, NO_EVENT);
            Uri previous = eventId == NO_EVENT ? null
                    : ContentUris.withAppendedId(Events.CONTENT_URI, eventId);
            if (call.method.equals("remove")) {
                if (previous != null) getContentResolver().delete(previous, null, null);
                calendarEvents().edit().remove(subscriptionId).apply();
                result.success(true);
                return;
            }

            ContentValues values = new ContentValues();
            Number start = call.argument("start");
            Number end = call.argument("end");
            values.put(Events.DTSTART, start.longValue());
            values.put(Events.DTEND, end.longValue());
            values.put(Events.EVENT_TIMEZONE, TimeZone.getDefault().getID());
            values.put(Events.TITLE, (String) call.argument("title"));
            values.put(Events.DESCRIPTION, (String) call.argument("description"));
            if (previous != null && getContentResolver().update(previous, values, null, null) > 0) {
                result.success(true);
                return;
            }

            Long calendarId = writableCalendar();
            if (calendarId == null) {
                result.success(false);
                return;
            }
            values.put(Events.CALENDAR_ID, calendarId);
            ArrayList<ContentProviderOperation> operations = new ArrayList<>();
            operations.add(ContentProviderOperation.newInsert(Events.CONTENT_URI)
                    .withValues(values)
                    .build());
            operations.add(ContentProviderOperation.newInsert(Reminders.CONTENT_URI)
                    .withValueBackReference(Reminders.EVENT_ID, 0)
                    .withValue(Reminders.MINUTES, 0)
                    .withValue(Reminders.METHOD, Reminders.METHOD_ALERT)
                    .build());
            ContentProviderResult[] inserted =
                    getContentResolver().applyBatch(CalendarContract.AUTHORITY, operations);
            Uri event = inserted[0].uri;
            if (event != null) {
                calendarEvents().edit().putLong(subscriptionId, ContentUris.parseId(event)).apply();
            }
            result.success(event != null);
        } catch (RuntimeException | RemoteException | OperationApplicationException failure) {
            result.success(false);
        }
    }

    private Long writableCalendar() {
        String where = Calendars.VISIBLE + " = 1 AND " + Calendars.CALENDAR_ACCESS_LEVEL + " >= ?";
        String[] level = {String.valueOf(Calendars.CAL_ACCESS_CONTRIBUTOR)};
        String order = Calendars.IS_PRIMARY + " DESC, " + Calendars._ID;
        try (Cursor calendars = getContentResolver().query(Calendars.CONTENT_URI,
                new String[]{Calendars._ID}, where, level, order)) {
            return calendars != null && calendars.moveToFirst() ? calendars.getLong(0) : null;
        }
    }
}
