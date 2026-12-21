//// The errors of the operating system that a connection can meet, by the
//// names that OTP gives them.

import gleam/dynamic.{type Dynamic}

/// An error of the OS, by the name that OTP gives it. The variants are the
/// names that OTP 28 (`erl_posix_str.c`) and OTP 29 (`erl_errno_str.c`) give
/// an errno on Linux, macOS, the BSDs, Solaris and Windows: each variant is
/// the atom of OTP, for example `Econnrefused` for `econnrefused` and
/// `ENoMore` for `e_no_more`. OTP 29 gives a name that is in neither list
/// (from the C library, or `errno_N` for an errno with no name): that name
/// is `Unlisted(name)`, so no error is lost.
pub type Posix {
  /// Argument list too long (OTP `e2big`).
  E2big
  /// OTP returned a platform-specific error (OTP `e_cancelled`).
  ECancelled
  /// OTP returned a platform-specific error (OTP `e_no_more`).
  ENoMore
  /// Permission denied (OTP `eacces`).
  Eacces
  /// Address already in use (OTP `eaddrinuse`).
  Eaddrinuse
  /// Can't assign requested address (OTP `eaddrnotavail`).
  Eaddrnotavail
  /// Advertise error (OTP `eadv`).
  Eadv
  /// Address family not supported by protocol family (OTP `eafnosupport`).
  Eafnosupport
  /// Resource temporarily unavailable (OTP `eagain`).
  Eagain
  /// OTP returned a platform-specific error (OTP `ealign`).
  Ealign
  /// Operation already in progress (OTP `ealready`).
  Ealready
  /// OTP returned a platform-specific error (OTP `eauth`).
  Eauth
  /// OTP returned a platform-specific error (OTP `ebadarch`).
  Ebadarch
  /// Bad exchange descriptor (OTP `ebade`).
  Ebade
  /// OTP returned a platform-specific error (OTP `ebadexec`).
  Ebadexec
  /// Bad file number (OTP `ebadf`).
  Ebadf
  /// File descriptor in bad state (OTP `ebadfd`).
  Ebadfd
  /// OTP returned a platform-specific error (OTP `ebadmacho`).
  Ebadmacho
  /// Not a data message (OTP `ebadmsg`).
  Ebadmsg
  /// Bad request descriptor (OTP `ebadr`).
  Ebadr
  /// RPC structure is bad (OTP `ebadrpc`).
  Ebadrpc
  /// Bad request code (OTP `ebadrqc`).
  Ebadrqc
  /// Invalid slot (OTP `ebadslt`).
  Ebadslt
  /// Bad font file format (OTP `ebfont`).
  Ebfont
  /// File busy (OTP `ebusy`).
  Ebusy
  /// OTP returned a platform-specific error (OTP `ecanceled`).
  Ecanceled
  /// OTP returned a platform-specific error (OTP `ecancelled`).
  Ecancelled
  /// OTP returned a platform-specific error (OTP `ecapmode`).
  Ecapmode
  /// No children (OTP `echild`).
  Echild
  /// Channel number out of range (OTP `echrng`).
  Echrng
  /// Communication error on send (OTP `ecomm`).
  Ecomm
  /// Software caused connection abort (OTP `econnaborted`).
  Econnaborted
  /// Connection refused (OTP `econnrefused`).
  Econnrefused
  /// Connection reset by peer (OTP `econnreset`).
  Econnreset
  /// Resource deadlock avoided (OTP `edeadlk`).
  Edeadlk
  /// Resource deadlock avoided (OTP `edeadlock`).
  Edeadlock
  /// Destination address required (OTP `edestaddrreq`).
  Edestaddrreq
  /// OTP returned a platform-specific error (OTP `edeverr`).
  Edeverr
  /// Mounting a dirty fs w/o force (OTP `edirty`).
  Edirty
  /// OTP returned a platform-specific error (OTP `ediscon`).
  Ediscon
  /// Math argument out of range (OTP `edom`).
  Edom
  /// OTP returned a platform-specific error (OTP `edoofus`).
  Edoofus
  /// Cross mount point (OTP `edotdot`).
  Edotdot
  /// Disk quota exceeded (OTP `edquot`).
  Edquot
  /// Duplicate package name (OTP `eduppkg`).
  Eduppkg
  /// File already exists (OTP `eexist`).
  Eexist
  /// Bad address in system call argument (OTP `efault`).
  Efault
  /// File too large (OTP `efbig`).
  Efbig
  /// OTP returned a platform-specific error (OTP `eftype`).
  Eftype
  /// Host is down (OTP `ehostdown`).
  Ehostdown
  /// Host is unreachable (OTP `ehostunreach`).
  Ehostunreach
  /// OTP returned a platform-specific error (OTP `ehwpoison`).
  Ehwpoison
  /// Identifier removed (OTP `eidrm`).
  Eidrm
  /// OTP returned a platform-specific error (OTP `eilseq`).
  Eilseq
  /// Initialization error (OTP `einit`).
  Einit
  /// Operation now in progress (OTP `einprogress`).
  Einprogress
  /// OTP returned a platform-specific error (OTP `eintegrity`).
  Eintegrity
  /// Interrupted system call (OTP `eintr`).
  Eintr
  /// Invalid argument (OTP `einval`).
  Einval
  /// OTP returned a platform-specific error (OTP `einvalidproctable`).
  Einvalidproctable
  /// OTP returned a platform-specific error (OTP `einvalidprovider`).
  Einvalidprovider
  /// I/O error (OTP `eio`).
  Eio
  /// OTP returned a platform-specific error (OTP `eipsec`).
  Eipsec
  /// Socket is already connected (OTP `eisconn`).
  Eisconn
  /// Illegal operation on a directory (OTP `eisdir`).
  Eisdir
  /// Is a name file (OTP `eisnam`).
  Eisnam
  /// OTP returned a platform-specific error (OTP `ekeyexpired`).
  Ekeyexpired
  /// OTP returned a platform-specific error (OTP `ekeyrejected`).
  Ekeyrejected
  /// OTP returned a platform-specific error (OTP `ekeyrevoked`).
  Ekeyrevoked
  /// Level 2 halted (OTP `el2hlt`).
  El2hlt
  /// Level 2 not synchronized (OTP `el2nsync`).
  El2nsync
  /// Level 3 halted (OTP `el3hlt`).
  El3hlt
  /// Level 3 reset (OTP `el3rst`).
  El3rst
  /// OTP returned a platform-specific error (OTP `elbin`).
  Elbin
  /// Cannot access a needed shared library (OTP `elibacc`).
  Elibacc
  /// Accessing a corrupted shared library (OTP `elibbad`).
  Elibbad
  /// Cannot exec a shared library directly (OTP `elibexec`).
  Elibexec
  /// Attempting to link in more shared libraries than system limit (OTP `elibmax`).
  Elibmax
  /// .lib section in a.out corrupted (OTP `elibscn`).
  Elibscn
  /// Link number out of range (OTP `elnrng`).
  Elnrng
  /// OTP returned a platform-specific error (OTP `elockunmapped`).
  Elockunmapped
  /// Too many levels of symbolic links (OTP `eloop`).
  Eloop
  /// OTP returned a platform-specific error (OTP `emediumtype`).
  Emediumtype
  /// Too many open files (OTP `emfile`).
  Emfile
  /// Too many links (OTP `emlink`).
  Emlink
  /// Message too long (OTP `emsgsize`).
  Emsgsize
  /// Multihop attempted (OTP `emultihop`).
  Emultihop
  /// File name too long (OTP `enametoolong`).
  Enametoolong
  /// Not available (OTP `enavail`).
  Enavail
  /// OTP returned a platform-specific error (OTP `eneedauth`).
  Eneedauth
  /// OTP returned a platform-specific error (OTP `enet`).
  Enet
  /// Network is down (OTP `enetdown`).
  Enetdown
  /// Network dropped connection on reset (OTP `enetreset`).
  Enetreset
  /// Network is unreachable (OTP `enetunreach`).
  Enetunreach
  /// File table overflow (OTP `enfile`).
  Enfile
  /// Anode table overflow (OTP `enoano`).
  Enoano
  /// OTP returned a platform-specific error (OTP `enoattr`).
  Enoattr
  /// No buffer space available (OTP `enobufs`).
  Enobufs
  /// No CSI structure available (OTP `enocsi`).
  Enocsi
  /// No data available (OTP `enodata`).
  Enodata
  /// No such device (OTP `enodev`).
  Enodev
  /// No such file or directory (OTP `enoent`).
  Enoent
  /// Exec format error (OTP `enoexec`).
  Enoexec
  /// OTP returned a platform-specific error (OTP `enokey`).
  Enokey
  /// No locks available (OTP `enolck`).
  Enolck
  /// Link has be severed (OTP `enolink`).
  Enolink
  /// OTP returned a platform-specific error (OTP `enomedium`).
  Enomedium
  /// Not enough memory (OTP `enomem`).
  Enomem
  /// OTP returned a platform-specific error (OTP `enomore`).
  Enomore
  /// No message of desired type (OTP `enomsg`).
  Enomsg
  /// Machine is not on the network (OTP `enonet`).
  Enonet
  /// Package not installed (OTP `enopkg`).
  Enopkg
  /// OTP returned a platform-specific error (OTP `enopolicy`).
  Enopolicy
  /// Bad proocol option (OTP `enoprotoopt`).
  Enoprotoopt
  /// No space left on device (OTP `enospc`).
  Enospc
  /// Out of stream resources or not a stream device (OTP `enosr`).
  Enosr
  /// Not a stream (OTP `enostr`).
  Enostr
  /// Unresolved symbol name (OTP `enosym`).
  Enosym
  /// Function not implemented (OTP `enosys`).
  Enosys
  /// OTP returned a platform-specific error (OTP `enotactive`).
  Enotactive
  /// Block device required (OTP `enotblk`).
  Enotblk
  /// OTP returned a platform-specific error (OTP `enotcapable`).
  Enotcapable
  /// Socket is not connected (OTP `enotconn`).
  Enotconn
  /// Not a directory (OTP `enotdir`).
  Enotdir
  /// Directory not empty (OTP `enotempty`).
  Enotempty
  /// Not a name file (OTP `enotnam`).
  Enotnam
  /// OTP returned a platform-specific error (OTP `enotrecoverable`).
  Enotrecoverable
  /// Socket operation on non-socket (OTP `enotsock`).
  Enotsock
  /// Operation not supported (OTP `enotsup`).
  Enotsup
  /// Inappropriate device for ioctl (OTP `enotty`).
  Enotty
  /// Name not unique on network (OTP `enotuniq`).
  Enotuniq
  /// No such device or address (OTP `enxio`).
  Enxio
  /// Operation not supported on socket (OTP `eopnotsupp`).
  Eopnotsupp
  /// Offset too large for file system (OTP `eoverflow`).
  Eoverflow
  /// OTP returned a platform-specific error (OTP `eownerdead`).
  Eownerdead
  /// Not owner (OTP `eperm`).
  Eperm
  /// Protocol family not supported (OTP `epfnosupport`).
  Epfnosupport
  /// Broken pipe (OTP `epipe`).
  Epipe
  /// Too many processes (OTP `eproclim`).
  Eproclim
  /// Bad procedure for program (OTP `eprocunavail`).
  Eprocunavail
  /// Program version wrong (OTP `eprogmismatch`).
  Eprogmismatch
  /// RPC program not available (OTP `eprogunavail`).
  Eprogunavail
  /// Protocol error (OTP `eproto`).
  Eproto
  /// Protocol not supported (OTP `eprotonosupport`).
  Eprotonosupport
  /// Protocol wrong type for socket (OTP `eprototype`).
  Eprototype
  /// OTP returned a platform-specific error (OTP `eproviderfailedinit`).
  Eproviderfailedinit
  /// OTP returned a platform-specific error (OTP `epwroff`).
  Epwroff
  /// OTP returned a platform-specific error (OTP `eqfull`).
  Eqfull
  /// Math result unrepresentable (OTP `erange`).
  Erange
  /// OTP returned a platform-specific error (OTP `erefused`).
  Erefused
  /// Remote address changed (OTP `eremchg`).
  Eremchg
  /// Remote device (OTP `eremdev`).
  Eremdev
  /// Pathname hit remote file system (OTP `eremote`).
  Eremote
  /// Remote i/o error (OTP `eremoteio`).
  Eremoteio
  /// OTP returned a platform-specific error (OTP `eremoterelease`).
  Eremoterelease
  /// OTP returned a platform-specific error (OTP `erestart`).
  Erestart
  /// OTP returned a platform-specific error (OTP `erfkill`).
  Erfkill
  /// Read-only file system (OTP `erofs`).
  Erofs
  /// RPC version is wrong (OTP `erpcmismatch`).
  Erpcmismatch
  /// Object is remote (OTP `erremote`).
  Erremote
  /// OTP returned a platform-specific error (OTP `eshlibvers`).
  Eshlibvers
  /// Can't send after socket shutdown (OTP `eshutdown`).
  Eshutdown
  /// Socket type not supported (OTP `esocktnosupport`).
  Esocktnosupport
  /// Invalid seek (OTP `espipe`).
  Espipe
  /// No such process (OTP `esrch`).
  Esrch
  /// Srmount error (OTP `esrmnt`).
  Esrmnt
  /// Stale remote file handle (OTP `estale`).
  Estale
  /// OTP returned a platform-specific error (OTP `estrpipe`).
  Estrpipe
  /// Timer expired (OTP `etime`).
  Etime
  /// Connection timed out (OTP `etimedout`).
  Etimedout
  /// Too many references: can't splice (OTP `etoomanyrefs`).
  Etoomanyrefs
  /// Text file or pseudo-device busy (OTP `etxtbsy`).
  Etxtbsy
  /// Structure needs cleaning (OTP `euclean`).
  Euclean
  /// Protocol driver not attached (OTP `eunatch`).
  Eunatch
  /// Too many users (OTP `eusers`).
  Eusers
  /// Version mismatch (OTP `eversion`).
  Eversion
  /// Operation would block (OTP `ewouldblock`).
  Ewouldblock
  /// Cross-device link (OTP `exdev`).
  Exdev
  /// Message tables full (OTP `exfull`).
  Exfull
  /// OTP returned a platform-specific error (OTP `notinitialised`).
  Notinitialised
  /// OTP returned a platform-specific error (OTP `service_not_found`).
  ServiceNotFound
  /// OTP returned a platform-specific error (OTP `syscallfailure`).
  Syscallfailure
  /// OTP returned a platform-specific error (OTP `sysnotready`).
  Sysnotready
  /// OTP returned a platform-specific error (OTP `type_not_found`).
  TypeNotFound
  /// OTP returned a platform-specific error (OTP `vernotsupported`).
  Vernotsupported
  /// A name that is not in the lists of OTP 28 and OTP 29.
  Unlisted(name: String)
}

/// The reason of a socket error was not an atom, so it is not an error
/// name of the operating system.
pub type NotAnAtom {
  /// Keeps the original Erlang reason when it is not an atom.
  NotAnAtom(reason: Dynamic)
}

/// Every listed `Posix` value (not `Unlisted`), in the order of their
/// names. A test checks this list against the lists of OTP.
///
/// ### Report the operating system error name and whether OTP lists it <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/posix_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/posix.{
///   type NotAnAtom, get_codes, get_name, reason_to_posix,
/// }
/// import gleam/dynamic.{type Dynamic}
/// import gleam/list.{contains}
/// import gleam/result.{map}
///
/// /// Report the operating system error name and whether OTP lists it.
/// pub fn format_os_reason(reason: Dynamic) -> Result(#(String, Bool), NotAnAtom) {
///   use code <- map(reason_to_posix(reason))
///   #(get_name(code), contains(get_codes(), code))
/// }
/// ```
pub fn get_codes() -> List(Posix) {
  [
    E2big,
    ECancelled,
    ENoMore,
    Eacces,
    Eaddrinuse,
    Eaddrnotavail,
    Eadv,
    Eafnosupport,
    Eagain,
    Ealign,
    Ealready,
    Eauth,
    Ebadarch,
    Ebade,
    Ebadexec,
    Ebadf,
    Ebadfd,
    Ebadmacho,
    Ebadmsg,
    Ebadr,
    Ebadrpc,
    Ebadrqc,
    Ebadslt,
    Ebfont,
    Ebusy,
    Ecanceled,
    Ecancelled,
    Ecapmode,
    Echild,
    Echrng,
    Ecomm,
    Econnaborted,
    Econnrefused,
    Econnreset,
    Edeadlk,
    Edeadlock,
    Edestaddrreq,
    Edeverr,
    Edirty,
    Ediscon,
    Edom,
    Edoofus,
    Edotdot,
    Edquot,
    Eduppkg,
    Eexist,
    Efault,
    Efbig,
    Eftype,
    Ehostdown,
    Ehostunreach,
    Ehwpoison,
    Eidrm,
    Eilseq,
    Einit,
    Einprogress,
    Eintegrity,
    Eintr,
    Einval,
    Einvalidproctable,
    Einvalidprovider,
    Eio,
    Eipsec,
    Eisconn,
    Eisdir,
    Eisnam,
    Ekeyexpired,
    Ekeyrejected,
    Ekeyrevoked,
    El2hlt,
    El2nsync,
    El3hlt,
    El3rst,
    Elbin,
    Elibacc,
    Elibbad,
    Elibexec,
    Elibmax,
    Elibscn,
    Elnrng,
    Elockunmapped,
    Eloop,
    Emediumtype,
    Emfile,
    Emlink,
    Emsgsize,
    Emultihop,
    Enametoolong,
    Enavail,
    Eneedauth,
    Enet,
    Enetdown,
    Enetreset,
    Enetunreach,
    Enfile,
    Enoano,
    Enoattr,
    Enobufs,
    Enocsi,
    Enodata,
    Enodev,
    Enoent,
    Enoexec,
    Enokey,
    Enolck,
    Enolink,
    Enomedium,
    Enomem,
    Enomore,
    Enomsg,
    Enonet,
    Enopkg,
    Enopolicy,
    Enoprotoopt,
    Enospc,
    Enosr,
    Enostr,
    Enosym,
    Enosys,
    Enotactive,
    Enotblk,
    Enotcapable,
    Enotconn,
    Enotdir,
    Enotempty,
    Enotnam,
    Enotrecoverable,
    Enotsock,
    Enotsup,
    Enotty,
    Enotuniq,
    Enxio,
    Eopnotsupp,
    Eoverflow,
    Eownerdead,
    Eperm,
    Epfnosupport,
    Epipe,
    Eproclim,
    Eprocunavail,
    Eprogmismatch,
    Eprogunavail,
    Eproto,
    Eprotonosupport,
    Eprototype,
    Eproviderfailedinit,
    Epwroff,
    Eqfull,
    Erange,
    Erefused,
    Eremchg,
    Eremdev,
    Eremote,
    Eremoteio,
    Eremoterelease,
    Erestart,
    Erfkill,
    Erofs,
    Erpcmismatch,
    Erremote,
    Eshlibvers,
    Eshutdown,
    Esocktnosupport,
    Espipe,
    Esrch,
    Esrmnt,
    Estale,
    Estrpipe,
    Etime,
    Etimedout,
    Etoomanyrefs,
    Etxtbsy,
    Euclean,
    Eunatch,
    Eusers,
    Eversion,
    Ewouldblock,
    Exdev,
    Exfull,
    Notinitialised,
    ServiceNotFound,
    Syscallfailure,
    Sysnotready,
    TypeNotFound,
    Vernotsupported,
  ]
}

/// The `Posix` value of the reason that OTP gives a socket error, for
/// example the atom `econnrefused`. A name that the type does not list is
/// `Unlisted(name)`, so no error is lost.
///
/// ### Report the operating system error name and whether OTP lists it <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/posix_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/posix.{
///   type NotAnAtom, get_codes, get_name, reason_to_posix,
/// }
/// import gleam/dynamic.{type Dynamic}
/// import gleam/list.{contains}
/// import gleam/result.{map}
///
/// /// Report the operating system error name and whether OTP lists it.
/// pub fn format_os_reason(reason: Dynamic) -> Result(#(String, Bool), NotAnAtom) {
///   use code <- map(reason_to_posix(reason))
///   #(get_name(code), contains(get_codes(), code))
/// }
/// ```
@external(erlang, "dream_postgres_posix_ffi", "from_reason")
pub fn reason_to_posix(reason: Dynamic) -> Result(Posix, NotAnAtom)

/// The name that OTP gives an error, for example `"econnrefused"`.
///
/// ### Report the operating system error name and whether OTP lists it <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/posix_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/posix.{
///   type NotAnAtom, get_codes, get_name, reason_to_posix,
/// }
/// import gleam/dynamic.{type Dynamic}
/// import gleam/list.{contains}
/// import gleam/result.{map}
///
/// /// Report the operating system error name and whether OTP lists it.
/// pub fn format_os_reason(reason: Dynamic) -> Result(#(String, Bool), NotAnAtom) {
///   use code <- map(reason_to_posix(reason))
///   #(get_name(code), contains(get_codes(), code))
/// }
/// ```
@external(erlang, "dream_postgres_posix_ffi", "name")
pub fn get_name(posix: Posix) -> String
