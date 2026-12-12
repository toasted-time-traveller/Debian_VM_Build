#!/usr/bin/env python3
"""Real PAM authentication check (libpam via ctypes). Run as container root.

Reads the password from stdin (first line); never from argv or environment and
never prints it.  This exercises the same PAM stack and shadow lookup that
polkit-agent-helper-1 uses (service polkit-1 by default), with
PAM_DISALLOW_NULL_AUTHTOK so a passwordless account cannot "pass".

Exit status: 0 authentication and account management succeeded,
             1 authentication refused, 2 account management refused,
             3 PAM could not be driven (missing libpam, bad service ...).
It cannot reproduce the systemd sandbox of a socket-activated helper; the
end-to-end pkexec test covers that layer.
"""
from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import re
import sys

PAM_PROMPT_ECHO_OFF, PAM_PROMPT_ECHO_ON, PAM_ERROR_MSG, PAM_TEXT_INFO = 1, 2, 3, 4
PAM_SUCCESS, PAM_DISALLOW_NULL_AUTHTOK = 0, 1


class PamMessage(ctypes.Structure):
    _fields_ = [('msg_style', ctypes.c_int), ('msg', ctypes.c_char_p)]


class PamResponse(ctypes.Structure):
    _fields_ = [('resp', ctypes.c_void_p), ('resp_retcode', ctypes.c_int)]


CONV = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.POINTER(PamMessage)),
                        ctypes.POINTER(ctypes.POINTER(PamResponse)), ctypes.c_void_p)


class PamConv(ctypes.Structure):
    _fields_ = [('conv', CONV), ('appdata_ptr', ctypes.c_void_p)]


def run(service: str, user: str, secret: bytes) -> tuple[int, str]:
    pam_name, libc_name = ctypes.util.find_library('pam'), ctypes.util.find_library('c')
    if not pam_name or not libc_name:
        return 3, 'libpam or libc not found'
    pam, libc = ctypes.CDLL(pam_name), ctypes.CDLL(libc_name)
    libc.calloc.restype = ctypes.c_void_p
    libc.calloc.argtypes = [ctypes.c_size_t, ctypes.c_size_t]
    libc.strdup.restype = ctypes.c_void_p
    libc.strdup.argtypes = [ctypes.c_char_p]
    pam.pam_start.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.POINTER(PamConv), ctypes.POINTER(ctypes.c_void_p)]
    pam.pam_authenticate.argtypes = [ctypes.c_void_p, ctypes.c_int]
    pam.pam_acct_mgmt.argtypes = [ctypes.c_void_p, ctypes.c_int]
    pam.pam_end.argtypes = [ctypes.c_void_p, ctypes.c_int]
    pam.pam_strerror.restype = ctypes.c_char_p
    pam.pam_strerror.argtypes = [ctypes.c_void_p, ctypes.c_int]

    def conv(n, msgs, resp, _data):
        arr = libc.calloc(n, ctypes.sizeof(PamResponse))
        if not arr:
            return 5  # PAM_BUF_ERR
        table = ctypes.cast(arr, ctypes.POINTER(PamResponse))
        for i in range(n):
            style = msgs[i].contents.msg_style
            if style in (PAM_PROMPT_ECHO_OFF, PAM_PROMPT_ECHO_ON):
                table[i].resp = libc.strdup(secret if style == PAM_PROMPT_ECHO_OFF else user.encode())
        resp[0] = table
        return PAM_SUCCESS

    callback = CONV(conv)
    handle = ctypes.c_void_p()
    rc = pam.pam_start(service.encode(), user.encode(), ctypes.byref(PamConv(callback, None)), ctypes.byref(handle))
    if rc != PAM_SUCCESS:
        return 3, 'pam_start failed'
    try:
        rc = pam.pam_authenticate(handle, PAM_DISALLOW_NULL_AUTHTOK)
        if rc != PAM_SUCCESS:
            return 1, 'authentication refused: ' + pam.pam_strerror(handle, rc).decode()
        rc = pam.pam_acct_mgmt(handle, 0)
        if rc != PAM_SUCCESS:
            return 2, 'account management refused: ' + pam.pam_strerror(handle, rc).decode()
        return 0, 'authentication and account management succeeded'
    finally:
        pam.pam_end(handle, rc)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--user', required=True)
    ap.add_argument('--service', default='polkit-1')
    a = ap.parse_args()
    if not re.fullmatch(r'[a-z_][a-z0-9_-]{0,31}', a.user) or not re.fullmatch(r'[A-Za-z0-9_.-]{1,64}', a.service):
        print('PAM_RESULT=invalid-arguments')
        return 3
    secret = sys.stdin.buffer.readline().rstrip(b'\r\n')
    if not secret:
        print('PAM_RESULT=no-password-supplied')
        return 3
    code, text = run(a.service, a.user, secret)
    print(f'PAM_SERVICE={a.service}\nPAM_RESULT={text}')
    return code


if __name__ == '__main__':
    raise SystemExit(main())
