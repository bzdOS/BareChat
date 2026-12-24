# GENERATED — do not edit, run python3 scripts/gen_schema.py

INSPECT_PORT = 9770
INSPECT_BASE = 'http://127.0.0.1:9770'
INSPECT_STATE = '/state'
INSPECT_SEMANTICS = '/semantics'
INSPECT_WIDGETS = '/widgets'
INSPECT_SCREENSHOT = '/screenshot'
INSPECT_ACTIVATE = '/activate'
INSPECT_SCROLL = '/scroll'
INSPECT_SET_TEXT = '/setText'
INSPECT_LOGIN = '/login'
INSPECT_TRACE = '/trace'
INSPECT_ENDPOINTS = {
    'state': ('/state', 'GET'),
    'semantics': ('/semantics', 'GET'),
    'widgets': ('/widgets', 'GET'),
    'screenshot': ('/screenshot', 'GET'),
    'activate': ('/activate', 'POST'),
    'scroll': ('/scroll', 'POST'),
    'set-text': ('/setText', 'POST'),
    'login': ('/login', 'POST'),
    'trace': ('/trace', 'GET'),
}
