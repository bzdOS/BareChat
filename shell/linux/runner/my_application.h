#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

// START_SHELL_RUNNER_APPLICATION_TYPE
/// purpose: Declares the MyApplication type used by the shell runner.
#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 *
 * Creates a new Flutter-based application.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new();
// END_SHELL_RUNNER_APPLICATION_TYPE

#endif  // FLUTTER_MY_APPLICATION_H_
