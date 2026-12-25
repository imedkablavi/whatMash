# WhatMash — Todo Module Architecture (v1.4.0+5)

**Todo — مهامي (Görevlerim)** is a lightweight, offline-first personal task manager integrated into WhatMash while staying **strictly isolated** from all financial records.

## Database Schema (v4)
Three new tables added via non-destructive migration `v3 → v4`:
1. **`todo_categories`**: 10 built-in bilingual categories (Programming, Study, Cleaning, Work, Exercise, Shopping, Reading, Personal, Appointments, Other) + unlimited user-created custom categories (`custom_name`, `icon_name`, `color_hex`, `is_archived`, `sort_order`).
2. **`todo_tasks`**: indexed on `(status, due_date)` and `(category_id)` (`title`, `description`, `category_id` FK `ON DELETE SET NULL`, `custom_category`, `priority` [`low`|`medium`|`high`], `status` [`pending`|`in_progress`|`completed`|`postponed`|`cancelled`], `due_date`, `reminder_at`, `completed_at`, `notes`, `created_at`, `updated_at`).
3. **`todo_notification_settings`**: singleton config row (`id=1`) for `reminders_enabled`, `upcoming_enabled`, `upcoming_minutes_before`, `overdue_enabled`, `overdue_notify_hour`, `overdue_notify_minute`, and `custom_templates_json`.

## Screens & Navigation (No 6th Bottom Tab)
Entry points preserve the clean 5-tab mobile bottom bar:
- Dashboard AppBar checklist icon (`Icons.checklist_rounded`) → `/todo`
- Dashboard **Todo Summary Card** (today, completed, overdue, progress bar, quick `+` button) → `/todo` & `/todo/new`
- Settings → **Todo — مهامي** → `/todo`

Routes (`parentNavigatorKey: rootNavigatorKey`, static paths before `:id`):
- `/todo` → `TodoHomeScreen`
- `/todo/new` → `TodoFormScreen`
- `/todo/categories` → `TodoCategoriesScreen`
- `/todo/settings` → `TodoNotificationSettingsScreen`
- `/todo/:id/edit` → `TodoFormScreen(taskId: id)`
- `/todo/:id` → `TodoDetailScreen(taskId: id)` (notification deep-link target)

## Reusable Quick Suggestions
- `lib/core/todo/todo_templates.dart` provides bilingual quick-add suggestions for all built-in categories plus user-saved custom templates stored in `todo_notification_settings.custom_templates_json`.
- Suggestions **never** auto-create tasks; tapping a chip only pre-fills the task form until the user explicitly taps Save.

## Local Notifications
- Dedicated channel: `whatmash_todo`.
- Non-overlapping deterministic ID ranges:
  - Exact reminder: `10000 + (taskId % 900)`
  - Upcoming lead-time: `11000 + (taskId % 900)`
  - Overdue daily reminder: `12000 + (taskId % 900)`
- Always cancels existing 3 IDs before rescheduling (duplicate prevention).
- Completed and cancelled tasks immediately cancel all reminders and are skipped during `rescheduleAllRules`.
- Notification payload `/todo/<taskId>` opens the exact task detail screen.
- Respects Android notification permissions and falls back to `inexactAllowWhileIdle` if exact alarms are restricted.

## Privacy & Isolation
- Zero analytics, zero cloud sync, zero external AI APIs, zero network transmission of task titles or notes.
- Existing financial indicators (Income, Outcome, Subscriptions) and the Android home-screen financial widget remain untouched.
