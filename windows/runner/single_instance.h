#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

// Guards the application against being launched twice from the same install
// directory (the directory that owns the app's data/ folder).
//
// Returns true when this process should keep starting: either it became the
// primary instance, or the guard itself could not be created and we fail
// open instead of blocking startup.
// Returns false when an existing instance from the same directory was found:
// its main window has been shown / restored / brought to the foreground and
// this process must exit immediately without creating any window or touching
// the database.
bool EnsureSingleInstanceOrActivateExisting();

#endif  // RUNNER_SINGLE_INSTANCE_H_
