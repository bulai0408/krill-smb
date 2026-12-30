// Umbrella header of the vendored libsmb2 for the Swift wrapper. Not part of the framework's interface.
// The libsmb2 headers take these from config.h, which stays private to the library.
#include <stddef.h>
#include <stdint.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>

#include <smb2/smb2.h>
#include <smb2/libsmb2.h>
#include <smb2/libsmb2-raw.h>

// libsmb2 keeps the last NT status until the next error. Clearing it before a call makes the
// status read after that call belong to it. (smb2_set_error is variadic, so Swift cannot call it.)
static inline void krill_smb2_clear_error(struct smb2_context *smb2) {
    smb2_set_error(smb2, "");
}
