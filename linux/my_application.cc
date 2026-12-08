// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef HAVE_AYATANA_APPINDICATOR
#include <libayatana-appindicator/app-indicator.h>
#endif

#include "atk_key_listener_guard.h"
#include "flutter/generated_plugin_registrant.h"

static GtkWindow* app_window = nullptr;
// REQ-PLAT-005 (#3319 remainder): the GtkHeaderBar set via
// gtk_window_set_titlebar in my_application_activate's `use_header_bar`
// branch, or nullptr on the traditional-titlebar fallback path (see that
// branch's own comment). auto_hide_titlebar_method_call_handler needs
// whichever one is actually in use to hide/show it — see that function's
// doc comment for why gtk_window_set_decorated alone isn't enough.
static GtkWidget* app_header_bar = nullptr;

static gboolean on_window_delete(GtkWidget* widget, GdkEventAny* event, gpointer user_data) {
  if (g_getenv("BARECHAT_CLOSE_TO_TRAY") != nullptr) {
    gtk_widget_hide(GTK_WIDGET(widget));
    return TRUE;
  }
  return FALSE;
}

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // REQ-PLAT-005 (#3319): backs the "Window theme" setting's
  // im.barechat/window_theme MethodChannel — see
  // window_theme_method_call_handler below. Kept alive for the app's
  // lifetime (freed in my_application_dispose), same pattern as
  // dart_entrypoint_arguments.
  FlMethodChannel* window_theme_channel;
  // REQ-PLAT-005 (#3319 remainder): backs the "Auto-hide title bar" setting's
  // im.barechat/auto_hide_titlebar MethodChannel — see
  // auto_hide_titlebar_method_call_handler below. Same lifetime pattern as
  // window_theme_channel.
  FlMethodChannel* auto_hide_titlebar_channel;
  // REQ-PLAT: exposes the top-level GtkWindow's X11 window id (or Wayland
  // surface) so the Dart side can hand it to xdg-desktop-portal as
  // parent_window, constraining the portal's file chooser dialog to the app
  // window (see lib/barechat/ui/utils.dart pickFilesOrShowError).
  FlMethodChannel* window_handle_channel;
#ifdef HAVE_AYATANA_APPINDICATOR
  // REQ-PLAT-005 (#3319 remainder): the close-to-tray icon, only ever
  // created when BARECHAT_CLOSE_TO_TRAY is set — see
  // my_application_activate and create_tray_indicator below. Freed in
  // my_application_dispose.
  AppIndicator* tray_indicator;
#endif
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// REQ-PLAT-005 (#3319): handles the Dart-side "Window theme" dropdown
// (lib/barechat/ui/platform_settings_page.dart via
// lib/barechat/features/window_theme.dart). `gtk-application-prefer-dark-theme`
// is the standard GtkSettings property most GTK3 themes (including Adwaita)
// key their dark variant off; "Dark" forces it on, "Light"/"System" both mean
// "don't force it" (GTK3 has no portable API to *force* light against a
// dark system theme, so those two are the same no-override state).
static void window_theme_method_call_handler(FlMethodChannel* channel,
                                              FlMethodCall* method_call,
                                              gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method, "setPreferDark") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean prefer_dark = (args != nullptr &&
                             fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                             fl_value_get_bool(args));
    GtkSettings* settings = gtk_settings_get_default();
    if (settings != nullptr) {
      g_object_set(settings, "gtk-application-prefer-dark-theme", prefer_dark, nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to respond to window_theme method call: %s", error->message);
  }
}

// REQ-PLAT-005 (#3319 remainder): handles the Dart-side "Auto-hide title
// bar" switch (lib/barechat/ui/platform_settings_page.dart via
// lib/barechat/features/auto_hide_titlebar.dart). This is real chrome
// removal, not cosmetic: `gtk_window_set_decorated` only affects WM-drawn,
// server-side decorations — it has no effect on a widget-based titlebar set
// via `gtk_window_set_titlebar` (the GtkHeaderBar path GNOME sessions use,
// see my_application_activate's `use_header_bar` branch), so this hides/
// shows `app_header_bar` directly when one exists, and only falls back to
// `gtk_window_set_decorated` for the traditional-titlebar path (non-GNOME
// desktops, where there is no such widget to begin with).
static void auto_hide_titlebar_method_call_handler(FlMethodChannel* channel,
                                                    FlMethodCall* method_call,
                                                    gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method, "setEnabled") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean hide = (args != nullptr &&
                     fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                     fl_value_get_bool(args));
    if (app_header_bar != nullptr) {
      gtk_widget_set_visible(app_header_bar, !hide);
    } else if (app_window != nullptr) {
      gtk_window_set_decorated(app_window, !hide);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to respond to auto_hide_titlebar method call: %s", error->message);
  }
}

// REQ-PLAT: exposes the top-level window's X11 window id so the Dart side
// can pass it to xdg-desktop-portal as parent_window, constraining the
// portal's file chooser dialog to the app window.
static void window_handle_method_call_handler(FlMethodChannel* channel,
                                            FlMethodCall* method_call,
                                            gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method, "getXid") == 0) {
    FlValue* result = nullptr;
#ifdef GDK_WINDOWING_X11
    if (app_window != nullptr) {
      GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(app_window));
      if (gdk_window != nullptr && GDK_IS_X11_WINDOW(gdk_window)) {
        Window xid = gdk_x11_window_get_xid(gdk_window);
        gchar buf[64];
        g_snprintf(buf, sizeof(buf), "x11:%lx", (unsigned long) xid);
        result = fl_value_new_string(buf);
      }
    }
#endif
    if (result != nullptr) {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to respond to window_handle method call: %s", error->message);
  }
}

#ifdef HAVE_AYATANA_APPINDICATOR
// REQ-PLAT-005 (#3319 remainder): "Show/Hide window" — the only way back
// once BARECHAT_CLOSE_TO_TRAY (see on_window_delete above) has hidden the
// window with no taskbar entry left to click.
static void on_tray_show_hide_activate(GtkMenuItem* item, gpointer user_data) {
  if (app_window == nullptr) return;
  if (gtk_widget_get_visible(GTK_WIDGET(app_window))) {
    gtk_widget_hide(GTK_WIDGET(app_window));
  } else {
    gtk_window_present(app_window);
  }
}

static void on_tray_quit_activate(GtkMenuItem* item, gpointer user_data) {
  g_application_quit(G_APPLICATION(user_data));
}

// REQ-PLAT-005 (#3319 remainder): builds the tray icon BARECHAT_CLOSE_TO_TRAY
// (on_window_delete, above) always implied but never actually had — without
// this, hiding the window on close left no GUI way to bring it back at all.
// Uses AyatanaAppIndicator (the actively-maintained fork of libappindicator;
// this is what current desktop environments' StatusNotifierWatcher
// implementations — e.g. KDE's built-in one, GNOME's via the "AppIndicator
// and KStatusNotifierItem Support" shell extension most distros ship it
// with — actually talk to) rather than GtkStatusIcon, which upstream GTK3
// deprecated in 3.14 in favor of the StatusNotifierItem/AppIndicator
// protocol this uses; GtkStatusIcon's own docs (gtk_status_icon_new) say
// exactly this and point at AppIndicator as the replacement. Only compiled
// in when libayatana-appindicator3-0.1 was found at configure time (see
// linux/CMakeLists.txt's optional, non-REQUIRED pkg_check_modules) so a
// toolchain missing that package still gets a working build, just without a
// tray icon — see this fix's own gap text for exactly which packaging
// manifests do/don't have the dependency yet.
static AppIndicator* create_tray_indicator(MyApplication* self) {
  // "barechat" matches linux/packaging/barechat.desktop's `Icon=barechat`
  // and Icon lookup depends on that name being installed into the running
  // icon theme by packaging (already required for the taskbar/alt-tab icon,
  // see REQ-PLAT-005's snap-icon fix) — not something this file can do
  // itself.
  AppIndicator* indicator = app_indicator_new(
      "im.barechat", "barechat", APP_INDICATOR_CATEGORY_COMMUNICATIONS);

  GtkWidget* menu = gtk_menu_new();

  GtkWidget* show_hide_item = gtk_menu_item_new_with_label("Show/Hide window");
  g_signal_connect(show_hide_item, "activate", G_CALLBACK(on_tray_show_hide_activate), nullptr);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), show_hide_item);

  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());

  GtkWidget* quit_item = gtk_menu_item_new_with_label("Quit");
  g_signal_connect(quit_item, "activate", G_CALLBACK(on_tray_quit_activate), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), quit_item);

  gtk_widget_show_all(menu);
  app_indicator_set_menu(indicator, GTK_MENU(menu));
  app_indicator_set_status(indicator, APP_INDICATOR_STATUS_ACTIVE);
  return indicator;
}
#endif  // HAVE_AYATANA_APPINDICATOR

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // REQ-PLAT-006: with the app already running (see my_application_new's
  // GApplication flags below), GLib delivers a second "activate" to this
  // same process — via D-Bus — instead of letting a second process start,
  // whenever an already-running instance is launched again. Without this
  // check, this function would build a brand-new GtkWindow/FlView every
  // time, i.e. a visible duplicate window in the same process. Instead,
  // just bring the existing window to the foreground.
  if (app_window != nullptr) {
    gtk_window_present(app_window);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
  // Lines added to the template start
  // Please re-add these lines after updating the linux build files
  // If the user explicitly requests to disable the header bar, switch back to 
  // using a traditional title bar
  const gchar* gtk_csd_env = g_getenv("GTK_CSD");
  if (gtk_csd_env != nullptr && g_strcmp0(gtk_csd_env, "1") != 0)
    use_header_bar = FALSE;
  // Lines added to the template end

  // REQ-PLAT-005/007 (#1860): the upstream template's comment above
  // says "If running on Wayland assume the header bar will work" — true for
  // GNOME Shell's own Wayland session, but issue #1860 reports a libhandy
  // "assertion failed" crash on Wayland compositors that are not GNOME
  // Shell (e.g. Sway), the same underlying libhandy/CSD problem the
  // GDK_WINDOWING_X11 block below already works around for non-GNOME X11
  // window managers (comment there: "Disable libhandy here, otherwise the
  // close button disappears on KDE X11"). Unlike X11,
  // gdk_x11_screen_get_window_manager_name() has no Wayland equivalent, so
  // detect the desktop environment the portable way instead:
  // XDG_CURRENT_DESKTOP is set by the session under both X11 and Wayland
  // (freedesktop.org menu-spec) — Sway sets it to "sway", KDE to "KDE",
  // GNOME to "GNOME", etc. Only skip disabling CSD when it actually
  // reports GNOME, so a GNOME Wayland session keeps today's behavior
  // unchanged and every other compositor (Wayland or X11) gets the same
  // traditional-titlebar fallback already proven to fix the analogous X11
  // KDE bug.
  const gchar* xdg_desktop = g_getenv("XDG_CURRENT_DESKTOP");
  if (xdg_desktop != nullptr && g_strstr_len(xdg_desktop, -1, "GNOME") == nullptr) {
    use_header_bar = FALSE;
    g_setenv("GTK_CSD", "0", TRUE);
  }
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
      // Lines added to the template start
      // Please re-add these lines after updating the linux build files
      // Disable libhandy here, otherwise the close button disappears on KDE X11
      g_setenv("GTK_CSD", "0", TRUE);
      // Lines added to the template end
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "BareChat");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
    // REQ-PLAT-005 (#3319 remainder): stashed so
    // auto_hide_titlebar_method_call_handler can hide/show this exact widget
    // later — see that function's doc comment for why
    // gtk_window_set_decorated alone can't do it on this path.
    app_header_bar = GTK_WIDGET(header_bar);
  } else {
    gtk_window_set_title(window, "BareChat");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // REQ-PLAT-005 (#3319): "Window theme" setting channel — see
  // window_theme_method_call_handler's doc comment. Registered once per
  // process (my_application_activate returns early above on a second
  // launch, before reaching here), freed in my_application_dispose.
  self->window_theme_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "im.barechat/window_theme", FL_METHOD_CODEC(fl_standard_method_codec_new()));
  fl_method_channel_set_method_call_handler(
      self->window_theme_channel, window_theme_method_call_handler, nullptr, nullptr);

  // REQ-PLAT-005 (#3319 remainder): "Auto-hide title bar" setting channel —
  // see auto_hide_titlebar_method_call_handler's doc comment. Same
  // registration pattern/lifetime as window_theme_channel above.
  self->auto_hide_titlebar_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "im.barechat/auto_hide_titlebar", FL_METHOD_CODEC(fl_standard_method_codec_new()));
  fl_method_channel_set_method_call_handler(
      self->auto_hide_titlebar_channel, auto_hide_titlebar_method_call_handler, nullptr, nullptr);

  // REQ-PLAT: window handle channel for parent_window in xdg-desktop-portal.
  self->window_handle_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "im.barechat/window_handle", FL_METHOD_CODEC(fl_standard_method_codec_new()));
  fl_method_channel_set_method_call_handler(
      self->window_handle_channel, window_handle_method_call_handler, nullptr, nullptr);

#ifdef HAVE_AYATANA_APPINDICATOR
  // REQ-PLAT-005 (#3319 remainder): only when close-to-tray was actually
  // requested — an indicator with no way to have hidden the window in the
  // first place would just be a redundant, confusing extra icon.
  if (g_getenv("BARECHAT_CLOSE_TO_TRAY") != nullptr) {
    self->tray_indicator = create_tray_indicator(self);
  }
#endif

  g_signal_connect(window, "delete-event", G_CALLBACK(on_window_delete), nullptr);

  if (g_getenv("FLUTTER_HEADLESS") == nullptr) {
    gtk_widget_show(GTK_WIDGET(window));
    gtk_widget_show(GTK_WIDGET(view));
    gtk_widget_grab_focus(GTK_WIDGET(view));
  }
  app_window = window;
}

// Implements GApplication::open.
//
// REQ-PLAT-006: deep-link argv forwarding. Reached two ways: (1) directly, in
// this same process, when this launch's own argv was a deep-link URI (see
// my_application_local_command_line's arg_looks_like_uri branch below, which
// calls g_application_open() instead of g_application_activate() for exactly
// that case); or (2) via GIO's own D-Bus "Open" forwarding — automatic once
// G_APPLICATION_HANDLES_OPEN is set (see my_application_new) — when a
// *second* launch's argv was a deep-link URI while this instance already
// owns the application-id. Case (2) is the open()-based counterpart of
// REQ-PLAT-006's already-working activate()-based single-instance dedup:
// delegating straight to my_application_activate reuses its
// `app_window != nullptr` check unchanged, so a deep-link-carrying second
// launch dedups exactly like a plain one always has (present the existing
// window, do not build a second one).
//
// `files`/`hint` are not otherwise acted on here. The `gtk` pub package
// (pulled in transitively via app_links_linux; see its own native plugin at
// ~/.pub-cache/hosted/pub.dev/gtk-2.2.0/linux/gtk_plugin.cc, already
// auto-registered below via fl_register_plugins) connects its own "open"
// signal handler to this same GApplication and forwards files/hint to Dart
// over the `gtk/application` MethodChannel as soon as this signal actually
// fires — which it never did before this fix, since nothing ever called
// g_application_open() with G_APPLICATION_HANDLES_OPEN set. Actually
// consuming that on the Dart side is a separate, narrower gap: this app's
// own app_links_linux dependency (lib/barechat/features/deep_links.dart's
// transitive plugin) only listens for that channel's "command-line" method,
// not "open" (see app_links_linux-1.0.3/lib/app_links_linux.dart:23-30) — so
// today this forwards the URI to the `gtk/application` channel correctly,
// but nothing downstream of it consumes that specific method yet. That's
// REQ-PLAT-022's job (deep links reaching a target room), not this one's —
// see this fix's own gap text.
static void my_application_open(GApplication* application, GFile** files, gint n_files, const gchar* hint) {
  if (g_getenv("BARECHAT_DEBUG_OPEN") != nullptr) {
    for (gint i = 0; i < n_files; i++) {
      g_autofree gchar* uri = g_file_get_uri(files[i]);
      g_printerr("BARECHAT_DEBUG_OPEN: received %s\n", uri);
    }
  }
  my_application_activate(application);
}

// REQ-PLAT-006: true if `arg` is a deep-link URI this app registers a
// handler for — the same three forms
// lib/barechat/features/deep_links.dart's `targetFromUri` recognizes
// (im.barechat:, matrix:, https://matrix.to/...), checked the same way (by
// URI scheme, then host for the https case) rather than a loose substring/
// prefix match that could misfire on an unrelated argument.
static gboolean arg_looks_like_uri(const gchar* arg) {
  if (arg == nullptr) return FALSE;
  const gchar* scheme = g_uri_peek_scheme(arg);
  if (scheme == nullptr) return FALSE;
  if (g_strcmp0(scheme, "im.barechat") == 0 || g_strcmp0(scheme, "matrix") == 0) {
    return TRUE;
  }
  if (g_strcmp0(scheme, "https") == 0) {
    g_autoptr(GUri) uri = g_uri_parse(arg, G_URI_FLAGS_PARSE_RELAXED, nullptr);
    return uri != nullptr && g_strcmp0(g_uri_get_host(uri), "matrix.to") == 0;
  }
  return FALSE;
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  gchar** argv = *arguments;
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(argv + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  // REQ-PLAT-006: a deep-link launch (e.g. `Exec=barechat %u` in
  // linux/packaging/barechat.desktop and flatpak/im.barechat.BareChat.desktop's
  // matching x-scheme-handler entries) passes exactly the URI as its sole
  // argument — dispatch that through g_application_open() (my_application_open,
  // above) instead of g_application_activate(), since activate() carries no
  // payload at all and so has no way to reach a second launch's argv on the
  // already-running primary instance. Every other case (no arguments, or
  // arguments that aren't a lone recognized URI) is completely unchanged from
  // before this fix — still exactly g_application_activate(), preserving
  // REQ-PLAT-006's already-working, already-tested single-instance-activation
  // dedup (my_application_activate's `app_window != nullptr` check) for the
  // plain-launch case exactly.
  if (argv[1] != nullptr && argv[2] == nullptr && arg_looks_like_uri(argv[1])) {
    g_autoptr(GFile) file = g_file_new_for_uri(argv[1]);
    GFile* files[] = { file };
    g_application_open(application, files, 1, "");
  } else {
    g_application_activate(application);
  }
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  // GTK is initialised now: an AT-SPI client going away while the user types
  // must not free the key listener GTK is calling (SIGSEGV in
  // gtk_main_do_event), see atk_key_listener_guard.h.
  atk_key_listener_guard_install();
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_theme_channel);
  g_clear_object(&self->auto_hide_titlebar_channel);
  g_clear_object(&self->window_handle_channel);
#ifdef HAVE_AYATANA_APPINDICATOR
  g_clear_object(&self->tray_indicator);
#endif
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // REQ-PLAT-006: G_APPLICATION_NON_UNIQUE used to be set here, which
  // explicitly disables GLib's D-Bus-backed single-instance enforcement —
  // every launch got its own process and its own window instead of the
  // second (and further) launches being forwarded to the already-running
  // instance. Using the default flags (0) makes this a real GApplication
  // singleton: g_application_register()/g_application_activate() in
  // my_application_local_command_line, below, now detect an already-owned
  // application-id and forward "activate" over D-Bus to the primary
  // instance instead of running locally, which my_application_activate
  // handles by presenting the existing window (see app_window check there).
  //
  // REQ-PLAT-006: G_APPLICATION_HANDLES_OPEN is required for
  // g_application_open() (my_application_local_command_line's deep-link
  // branch, my_application_open's vfunc override) to do anything at all —
  // without it, g_application_open() is a documented no-op (GLib asserts the
  // flag is set before doing anything, both locally and for the D-Bus "Open"
  // forwarding a second, remote launch needs). It does not change the
  // existing single-instance/NON_UNIQUE behavior above in any way.
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_HANDLES_OPEN,
                                     nullptr));
}
