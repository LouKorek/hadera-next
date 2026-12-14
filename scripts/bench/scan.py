"""Every live screen in four sizes, with invented data and no database.

Builds nothing by itself: run.sh builds the app against a made-up address, serves it, and calls this file.
The browser's calls to the database are answered here from FIXTURES (invented names and numbers only).
For each screen and size it saves a picture and fails on: a page wider than the screen, an error in the console,
a tap target on a phone smaller than 40px. Pictures land in /tmp/hn-bench.
"""
import asyncio, base64, json, re, sys, time
from urllib.parse import urlparse, parse_qs
from playwright.async_api import async_playwright

BASE = sys.argv[1] if len(sys.argv) > 1 else 'http://127.0.0.1:4179'
OUT = __import__('os').environ.get('BENCH_OUT', '/tmp/hn-bench')
SIZES = [('small-phone', 360, 640), ('phone', 390, 844), ('tablet', 820, 1180), ('desktop', 1366, 900)]
U, P, S = '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000b1'
def uid(n): return f'00000000-0000-4000-8000-{n:012d}'
DEPS = [{'id': uid(101), 'code': 'seniors', 'name': 'בוגרים', 'sort': 1}, {'id': uid(102), 'code': 'youth_upper', 'name': 'מחלקת נוער – חטיבה עליונה', 'sort': 2}]
TEAM_NAMES = [('בוגרים', 101, 'ליגה לאומית', None), ('נוער', 102, 'ליגת העל לנוער', '2429'), ('נערים א על', 102, 'ליגת העל לנערים א', '2316'), ('נערים ב על', 102, None, '2724'), ('נערים א מערב', 102, None, '7331')]
TEAMS = [{'id': uid(200 + i), 'department_id': uid(d), 'name': n, 'age_group': None, 'league': l, 'ifa_team_no': no, 'sort': i, 'is_active': True} for i, (n, d, l, no) in enumerate(TEAM_NAMES)]
FIRST = ['אורי', 'נועם', 'איתי', 'יובל', 'עידו', 'רון', 'תומר', 'אדם', 'מוחמד', 'אחמד', 'דניאל', 'עומר', 'ליאם', 'יהונתן']
LAST = ['לדוגמה', 'דוגמאי', 'בדיקה', 'ניסיון', 'אבו-דוגמה', 'הדגמה', 'מבחן']
STATUS = ['active'] * 9 + ['loan_in', 'loan_out', 'trial']
SQUAD = [{'player_id': uid(1000 + i), 'name_check': i % 9 == 0, 'full_name': f'{FIRST[i % len(FIRST)]} {LAST[(i * 3) % len(LAST)]}', 'birth_date': f'{2008 + i % 4}-{1 + i % 12:02d}-{1 + (i * 7) % 28:02d}',
          'team_id': TEAMS[1 + i % 4]['id'], 'team_name': TEAMS[1 + i % 4]['name'], 'status': STATUS[i % len(STATUS)], 'years_at_club': i % 6 or None,
          'minutes_target': [0.55, 0.4, None, 0.7][i % 4], 'loan_club': 'מועדון לדוגמה' if STATUS[i % len(STATUS)].startswith('loan') else None,
          'ifa_player_no': str(900000 + i * 37)} for i in range(46)]
PROFILE = {'id': U, 'username': 'bench', 'full_name': 'משתמש בדיקה', 'phone': None, 'role': 'owner', 'status': 'active', 'lang': 'he', 'org_id': uid(1), 'project_id': P,
           'department_ids': [], 'team_ids': [], 'tours_seen': ['overview', 'users', 'players', 'player', 'squads', 'settings', 'files', 'sync', 'documents', 'contracts', 'contract', 'contract-drafts', 'contract-draft', 'payments', 'liabilities', 'review', 'doc-reading', 'deadlines', 'transfers', 'contract-clauses', 'notifications', 'bell', 'assistant', 'reports'], 'invite_expires_at': None,
           'invite_accepted_at': '2026-12-01T10:00:00Z', 'approved_at': '2026-12-01T10:00:00Z', 'last_seen_at': '2026-12-13T09:00:00Z', 'created_at': '2026-12-01T10:00:00Z'}
USERS = [PROFILE] + [dict(PROFILE, id=uid(50 + i), username=u, full_name=n, role=r, status=s, last_seen_at=ls, invite_accepted_at=ia)
                     for i, (u, n, r, s, ls, ia) in enumerate([('finance1', 'כספים לדוגמה', 'finance', 'active', '2026-12-12T08:00:00Z', '2026-12-02T08:00:00Z'),
                                                               ('coach1', 'מאמן לדוגמה', 'coach', 'active', None, None), ('old1', 'משתמש נעול', 'observer', 'locked', '2026-11-01T08:00:00Z', '2026-10-02T08:00:00Z')])]
AREAS = ['contracts', 'payments', 'finance', 'documents', 'private', 'players', 'squads', 'transfers', 'review', 'assistant', 'files', 'sync', 'users', 'settings', 'reports']
# user types (14.12.2026): one user of each new type, the scoped ones with their department or teams (invented names)
USERS += [dict(PROFILE, id=uid(60 + i), username=u, full_name=n, role=r, status='active', department_ids=dd, team_ids=tt, last_seen_at=None, invite_accepted_at=None)
          for i, (u, n, r, dd, tt) in enumerate([('board1', 'חבר הנהלה לדוגמה', 'board', [], []), ('youth.mgr', 'מנהל נוער לדוגמה', 'dept_manager', [uid(102)], []),
                                                  ('coach.youth', 'מאמן נוער לדוגמה', 'coach', [], [uid(201)]), ('scout1', 'סקאוט לדוגמה', 'scout', [], []),
                                                  ('sport1', 'מנהל מקצועי לדוגמה', 'sporting', [], []), ('tm1', 'מנהל קבוצה לדוגמה', 'team_manager', [], [uid(202)]),
                                                  ('med1', 'פיזיותרפיסט לדוגמה', 'medical', [], [])])]
# the matrix, as role_level() of 20261214160000_user_types.sql sets it (the database tests check role_matrix() against role_level)
ALL_AREAS = ['contracts', 'deadlines', 'payments', 'finance', 'documents', 'private', 'players', 'squads', 'transfers', 'review', 'assistant', 'files', 'sync', 'users', 'settings',
             'reports', 'staff', 'dues', 'attendance', 'training', 'matches', 'physical', 'evaluations', 'medical', 'equipment', 'facilities', 'parents', 'registration', 'scouting', 'dashboards']
_M = {'finance': ({'payments', 'finance'}, {'contracts', 'deadlines', 'documents', 'private', 'players', 'squads', 'transfers', 'review', 'assistant', 'reports'}),
      'board': (set(), {'players', 'squads', 'contracts', 'deadlines', 'payments', 'finance', 'transfers', 'reports', 'dashboards'}),
      'dept_manager': ({'players', 'squads'}, {'contracts', 'deadlines', 'payments', 'transfers', 'review', 'assistant', 'reports'}),
      'coach': (set(), {'players', 'squads', 'training', 'matches', 'attendance', 'evaluations', 'physical'}),
      'scout': ({'scouting', 'evaluations', 'matches'}, {'players', 'squads', 'transfers', 'deadlines'}),
      'sporting': ({'players', 'squads', 'transfers', 'scouting', 'evaluations', 'matches', 'training'}, {'contracts', 'deadlines', 'review', 'reports', 'assistant'}),
      'team_manager': ({'players', 'squads', 'registration', 'attendance', 'equipment'}, {'private'}),
      'medical': ({'medical'}, {'players', 'squads'}), 'observer': (set(), {'players', 'squads'})}
def role_level(r, a): return 2 if r in ('owner', 'admin') else 2 if a in _M[r][0] else 1 if a in _M[r][1] else 0
SCOPE = {'owner': 'all', 'admin': 'all', 'finance': 'all', 'board': 'all', 'scout': 'all', 'sporting': 'all', 'dept_manager': 'scoped', 'coach': 'scoped', 'team_manager': 'teams', 'medical': 'optional', 'observer': 'optional'}
ROLE_ORDER = ['owner', 'admin', 'finance', 'board', 'dept_manager', 'coach', 'scout', 'sporting', 'team_manager', 'medical', 'observer']
ROLE_MATRIX = {'areas': ALL_AREAS, 'roles': [{'role': r, 'scope': SCOPE[r], 'levels': {a: role_level(r, a) for a in ALL_AREAS}} for r in ROLE_ORDER]}
# signed in as another type (?bench=as_<role>): his profile, his levels (deadlines also with contracts, as user_level() reads it) and his teams
AS = {'board': ([], []), 'dept_manager': ([uid(102)], []), 'coach': ([], [uid(201)]), 'scout': ([], []), 'sporting': ([], []), 'team_manager': ([], [uid(202)]), 'medical': ([], [])}
def as_access(r): return {a: max(role_level(r, a), role_level(r, 'contracts')) if a == 'deadlines' else role_level(r, a) for a in ALL_AREAS}
P0 = SQUAD[0]
TABLES = {
    'profiles': USERS, 'projects': [{'id': P, 'name': 'הפועל חדרה', 'slug': 'hadera', 'timezone': 'Asia/Jerusalem', 'sharepoint_root': 'Hadera System', 'settings': {}}],
    'seasons': [{'id': S, 'project_id': P, 'label': '2026/27', 'starts_on': '2026-07-01', 'ends_on': '2027-06-30', 'is_current': True}],
    'departments': DEPS, 'teams': TEAMS,
    'players': [{'id': r['player_id'], 'full_name': r['full_name'], 'first_name': r['full_name'].split(' ')[0], 'last_name': ' '.join(r['full_name'].split(' ')[1:]), 'name_check': i == 0, 'birth_date': r['birth_date'], 'position': None, 'notes': None} for i, r in enumerate(SQUAD)],
    'team_players': [dict(player_id=r['player_id'], team_id=r['team_id'], season_id=S, status=r['status'], years_at_club=r['years_at_club'], minutes_target=r['minutes_target'], loan_club=r['loan_club']) for r in SQUAD],
    'player_registrations': [{'player_id': r['player_id'], 'season_id': S, 'ifa_player_no': r['ifa_player_no']} for r in SQUAD],
    'player_aliases': [{'player_id': P0['player_id'], 'alias': 'לדוגמא אורי'}],
    'player_private': [{'player_id': P0['player_id'], 'id_number': '000000018', 'address': 'רחוב לדוגמה 1, חדרה'}],
    'player_guardians': [{'id': uid(9001), 'player_id': P0['player_id'], 'full_name': 'הורה לדוגמה', 'relation': 'parent', 'phone': '050-0000000', 'id_number': '000000026'}],
}
FILES = [{'id': uid(7000), 'path': 'רשימות שחקנים לדוגמה 2026-27.xls', 'name': 'רשימות שחקנים לדוגמה 2026-27.xls', 'folder': None, 'player_folder': None, 'kind': 'sheet', 'size': 184320, 'modified_at': '2026-12-01T09:00:00Z', 'player_id': None, 'storage_path': 'x/1.xls', 'uploaded_at': '2026-12-13T18:00:00Z', 'read_at': '2026-12-13T18:00:05Z', 'rows_read': 194}] + [
    {'id': uid(7001 + i), 'path': f"חוזי נוער לדוגמה/{r['full_name']}/הסכם שחקן {i + 1}.pdf", 'name': f'הסכם שחקן קטין - סריקה {i + 1}.pdf', 'folder': 'חוזי נוער לדוגמה', 'player_folder': r['full_name'], 'kind': 'contract',
     'size': 900000 + i * 173000, 'modified_at': f'2026-11-{10 + i:02d}T09:00:00Z', 'player_id': r['player_id'] if i % 4 else None, 'storage_path': f'x/{i}.pdf', 'uploaded_at': '2026-12-13T18:00:00Z' if i != 5 else None, 'read_at': None, 'rows_read': None, 'removed_at': None}
    for i, r in enumerate(SQUAD[:9])]
TABLES.update({'files': FILES, 'sync_state': [{'project_id': P, 'connection': 'not_configured', 'last_sync_at': None, 'last_manual_at': '2026-12-13T18:00:09Z', 'last_error': None}],
    'sync_runs': [{'id': uid(8001), 'kind': 'manual', 'started_at': '2026-12-13T18:00:00Z', 'finished_at': '2026-12-13T18:00:09Z', 'files_seen': 88, 'files_new': 88, 'files_changed': 0, 'rows_read': 751, 'error': None},
                  {'id': uid(8000), 'kind': 'manual', 'started_at': '2026-12-12T11:30:00Z', 'finished_at': None, 'files_seen': 88, 'files_new': 0, 'files_changed': 2, 'rows_read': 0, 'error': '2 files failed'}]})
CST = ['active', 'active', 'unsigned', 'ending', 'active', 'ended', 'active', 'unsigned']
CONTRACTS = [{'id': uid(6000 + i), 'player_id': r['player_id'], 'full_name': r['full_name'], 'team_id': r['team_id'], 'team_name': r['team_name'], 'origin': 'document' if i % 5 == 4 else 'sheet',
              'signed': [True, True, False, True, None][i % 5], 'sheet_has_contract': [True, False, None][i % 3], 'needs_new': i == 3, 'starts_on': '2026-08-01' if i % 3 == 0 else None,
              'ends_on': [f'2027-05-31', '2028-05-31', None, '2027-02-28', '2027-06-30', '2026-11-30'][i % 6], 'ends_approx': i % 4 == 1, 'ends_text': ['31.5.27', '5.28', 'סוף עונה', '2.27', '2027', '11.26'][i % 6],
              'monthly_agorot': None if i % 5 == 4 else [150000, 175000, 80000, 0, 250000][i % 5], 'pay_months': None if i % 5 == 4 else 10, 'season_total_agorot': None if i % 5 == 4 else [1500000, 1750000, 800000, 0, 2500000][i % 5],
              'documents': [1, 0, 2, 0, 1][i % 5], 'disagreements': 2 if i in (1, 6) else 0, 'state': CST[i % len(CST)]} for i, r in enumerate(SQUAD[:16])]
C1 = CONTRACTS[1]
TABLES.update({'contracts': [{'id': c['id'], 'player_id': c['player_id'], 'season_id': S, 'terms_text': 'פטור ממיסי מועדון. מענק של 2,000 ₪ על עלייה לפלייאוף.' if c is C1 else None} for c in CONTRACTS],
    'contract_claims': [{'id': uid(6500 + i), 'contract_id': C1['id'], 'field': f, 'source': src, 'origin': o, 'value': v} for i, (f, src, o, v) in enumerate([
        ('monthly_agorot', 'sheet', 'רשימות שחקנים לדוגמה 2026-27.xls · נוער', '1500'), ('monthly_agorot', 'sheet', 'משכורות לדוגמה.xls · שחקנים', '1750'), ('monthly_agorot', 'manual', '', '175000'),
        ('season_total_agorot', 'sheet', 'רשימות שחקנים לדוגמה 2026-27.xls · נוער', '15000'), ('season_total_agorot', 'sheet', 'משכורות לדוגמה.xls · שחקנים', '17500'),
        ('ends_on', 'sheet', 'רשימות שחקנים לדוגמה 2026-27.xls · נוער', '5.28'), ('signed', 'sheet', 'רשימות שחקנים לדוגמה 2026-27.xls · נוער', 'כן')])],
    'change_log': [{'id': 3, 'contract_id': C1['id'], 'field': 'monthly_agorot', 'old_value': '150000', 'new_value': '175000', 'source': 'manual', 'at': '2026-12-13T19:00:00Z'},
                   {'id': 2, 'contract_id': C1['id'], 'field': 'ends_on', 'old_value': None, 'new_value': '2028-05-31', 'source': 'sheet', 'at': '2026-12-13T18:00:00Z'},
                   {'id': 1, 'contract_id': C1['id'], 'field': 'signed', 'old_value': None, 'new_value': 'true', 'source': 'sheet', 'at': '2026-12-13T18:00:00Z'}]})
for f in FILES:
    if f['kind'] == 'contract' and f['player_id'] is None: f['player_id'] = C1['player_id']
# the contract generator: two drafts and one agreement issued for signature (invented players, invented sums)
D_YOUTH = {'player_name': P0['full_name'], 'player_id': '000000018', 'player_dob': P0['birth_date'], 'player_addr': 'רחוב לדוגמה 1, חדרה', 'player_phone': '050-0000000',
           'player_email': 'example@example.com', 'g1_name': 'הורה לדוגמה', 'g1_id': '000000026', 'g1_phone': '050-0000001', 'team': 'נוער', 'seasons': '2026/27–2027/28',
           'start': '2026-07-01', 'end': '2028-06-30', 'end_cap': '2028-07-15', 'status': 'שחקן חופשי, שאינו רשום באגודה אחרת', 'pay_rows': [
               {'season': '2026/27', 'amount': '1500', 'months': 'ספטמבר עד יוני', 'count': '10'}, {'season': '2027/28', 'amount': '1750', 'months': 'ספטמבר עד יוני', 'count': '10'}],
           'grant': '', 'envelope': 'אימון כוח פעמיים בשבוע', 'benefits': 'ערכת אימון ופטור מדמי חבר', 'pt_on': True, 'pt_pct': '40', 'pt_points': 'סוף הסיבוב הראשון',
           'opt_on': True, 'opt_kind': 'אופציה למועדון', 'opt_season': '2028/29', 'opt_until': '2028-05-01', 'opt_terms': '2,000 ₪ לחודש', 'so_on': True, 'so_pct': '10', 'so_cap': '50000',
           'loan_pay': 'המועדון ימשיך לשלם, אלא אם הקבוצה השואלת קיבלה זאת על עצמה.', 'talk_by': '2027-04-30', 'special': '', 'sign_date': '2026-12-13', 'sign_place': 'חדרה'}
DRAFTS = [
    {'id': uid(5001), 'seq': 1, 'kind': 'youth-minor', 'player_id': P0['player_id'], 'season_id': S, 'title': f"הפועל חדרה - הסכם שחקן מחלקת הנוער - {P0['full_name']} - 2026-27", 'status': 'draft', 'issued_at': None, 'updated_at': '2026-12-13T20:00:00Z', 'data': D_YOUTH},
    {'id': uid(5002), 'seq': 2, 'kind': 'senior', 'player_id': SQUAD[1]['player_id'], 'season_id': S, 'title': f"הפועל חדרה - נספח תנאים לשחקן בוגר - {SQUAD[1]['full_name']} - 2026-27", 'status': 'draft', 'issued_at': None, 'updated_at': '2026-12-12T11:00:00Z',
     'data': {'player_name': SQUAD[1]['full_name'], 'seasons': '2026/27', 'start': '2026-07-01', 'end': '2027-06-30', 'salary_rows': [{'season': '2026/27', 'amount': '12000', 'count': '12'}], 'sign_place': 'חדרה'}},
    {'id': uid(5003), 'seq': 3, 'kind': 'youth-adult', 'player_id': SQUAD[2]['player_id'], 'season_id': S, 'title': f"הפועל חדרה - הסכם שחקן מחלקת הנוער - {SQUAD[2]['full_name']} - 2026-27", 'status': 'issued', 'issued_at': '2026-12-10T09:00:00Z', 'updated_at': '2026-12-10T09:00:00Z',
     'data': dict(D_YOUTH, player_name=SQUAD[2]['full_name'])},
]
TABLES['contract_drafts'] = DRAFTS
# the pay table of the season (invented sums): pay months August to May, each due on the 9th of the next month.
# Months due before today are past; the bench runs on the real date, so in December 2026 August to November are past.
import datetime
TODAY = datetime.date.today().isoformat()
PAY_MONTHS = [f'{2026 + (m < 7)}-{m:02d}-01' for m in (8, 9, 10, 11, 12, 1, 2, 3, 4, 5)]
def due_on(mo): y, m = int(mo[:4]), int(mo[5:7]); return f'{y + (m == 12)}-{m % 12 + 1:02d}-09'
PAST = [due_on(mo) <= TODAY for mo in PAY_MONTHS]
def sheet(a): return {'sheet': a}
def rec(*amounts, sheet_a=None, note=None): return {'rows': list(amounts), 'sheet': sheet_a, 'note': note}
# per player: (monthly due in agorot or None, {month index: what was paid})
PLANS = [
    (150000, {0: sheet(150000), 1: rec(140000, sheet_a=150000, note='הועבר בהעברה בנקאית'), 2: sheet(150000), 3: sheet(150000)}),   # a month where the sheet and the record differ
    (175000, {0: sheet(175000), 1: sheet(175000), 2: sheet(175000), 3: rec(175000), 4: rec(50000, note='מקדמה')}),                    # partly paid ahead of time
    (80000, {}),                                                                                                                      # due and nothing paid
    (None, {0: sheet(60000), 1: sheet(60000), 2: sheet(60000)}),                                                                      # paid with no contract sum
    (250000, {0: sheet(250000), 1: sheet(250000), 2: sheet(300000), 3: sheet(250000)}),                                               # one month paid beyond
    (120000, {0: sheet(120000), 1: sheet(120000), 2: sheet(120000), 3: sheet(60000)}),                                                # partly paid and late
    (100000, {0: sheet(100000), 1: sheet(100000), 2: sheet(100000), 3: sheet(100000)}),                                               # all paid so far
    (90000, {0: sheet(90000), 2: sheet(90000)}),                                                                                      # one month skipped
    (200000, {0: sheet(200000), 1: sheet(200000), 2: rec(100000, 100000), 3: sheet(200000)}),                                         # paid in two parts
    (60000, {0: sheet(60000), 1: sheet(60000), 2: sheet(60000), 3: sheet(60000), 4: sheet(60000)}),                                   # paid ahead in full
    (130000, {0: sheet(130000), 1: sheet(130000), 2: sheet(130000), 3: rec(130000, sheet_a=130000)}),                                 # sheet and record agree
    (110000, {0: sheet(110000), 1: sheet(110000), 3: sheet(55000)}),
]
PAY_PLAYERS = [r for i, r in enumerate(SQUAD) if i % 4 != 3][:len(PLANS)]   # three teams
PAY = []
for n, (r, (monthly, paid)) in enumerate(zip(PAY_PLAYERS, PLANS)):
    months = []
    for i, mo in enumerate(PAY_MONTHS):
        x = paid.get(i, {})
        rows = [{'id': uid(30000 + n * 100 + i * 10 + k), 'amount': a, 'paid_on': f'{mo[:8]}2{k}', 'note': x.get('note')} for k, a in enumerate(x.get('rows', []))]
        manual = sum(e['amount'] for e in rows) if rows else None
        sh = x.get('sheet')
        if monthly is None and manual is None and sh is None: continue
        months.append({'month': mo, 'due': monthly, 'due_on': due_on(mo) if monthly else None, 'paid': manual if manual is not None else sh, 'sheet': sh, 'manual': manual, 'rows': rows})
    due = sum(m['due'] or 0 for m in months)
    PAY.append({'player_id': r['player_id'], 'full_name': r['full_name'], 'last_name': r['full_name'].split(' ', 1)[1], 'team_name': r['team_name'], 'contract_id': None,
                'monthly_agorot': monthly, 'pay_months': 10 if monthly else None, 'season_due_agorot': due,
                'due_to_date_agorot': sum(m['due'] or 0 for m in months if m['due_on'] and m['due_on'] <= TODAY), 'paid_agorot': sum(m['paid'] or 0 for m in months), 'months': months})
# stage 6: the reading of the contract files and the review list (invented players, invented sums)
CFILES = [f for f in FILES if f['kind'] == 'contract']
SIG_OK = {'player': True, 'parents': True, 'club': True, 'budget_control': None}
FACTS = [
    {'doc_kind': 'club_youth', 'starts_on': '2026-07-01', 'ends_on': '2028-06-30', 'is_minor': True, 'signatures': SIG_OK,
     'pay': [{'season': '2026/27', 'monthly': 1500, 'months': 10, 'total': 15000, 'kind': 'salary'}, {'season': '2027/28', 'monthly': 1750, 'months': 10, 'total': 17500, 'kind': 'salary'}]},
    {'doc_kind': 'minor', 'starts_on': '2026-08-01', 'ends_on': '2027-06-30', 'is_minor': True, 'signatures': {'player': True, 'parents': False, 'club': True, 'budget_control': False},
     'pay': [{'season': '2026/27', 'monthly': 800, 'months': 10, 'total': None, 'kind': 'salary'}, {'season': '2026/27', 'monthly': 200, 'months': 10, 'total': None, 'kind': 'travel'}]},
    {'doc_kind': 'letter', 'starts_on': None, 'ends_on': None, 'is_minor': None, 'signatures': {'player': None, 'parents': None, 'club': True, 'budget_control': None}, 'pay': []},
]
QST = ['done', 'done', 'done', 'failed', 'reading', 'queued', 'queued', 'queued', 'queued']
QUEUE = []
for i, f in enumerate(CFILES):
    st = QST[i % len(QST)]
    pl = next((r for r in SQUAD if r['player_id'] == f['player_id']), None)
    QUEUE.append({'file_id': f['id'], 'file_name': f['name'], 'path': f['path'], 'player_id': f['player_id'], 'player_name': pl and pl['full_name'], 'team_name': pl and pl['team_name'],
                  'size': f['size'], 'status': st, 'model': 'claude-opus-5-5' if st in ('done', 'reading') else None, 'pages': [3, 2, 1][i] if st == 'done' else None,
                  'est_input_tokens': 4200 + i * 900 if st in ('queued', 'reading') else None, 'input_tokens': 4100 if st == 'done' else None, 'output_tokens': 900 if st == 'done' else None,
                  'cost_micro': [34400, 29800, 4100][i] if st == 'done' else None, 'finished_at': '2026-12-13T19:00:00Z' if st in ('done', 'failed') else None,
                  'error': 'http 400 invalid_request_error: the PDF is encrypted' if st == 'failed' else None, 'facts': FACTS[i] if st == 'done' else None, 'binding': (st == 'done' and i == 0),
                  'run_id': uid(8800) if st in ('reading', 'queued') else None, 'attempts': 1, 'next_try_at': '2099-01-01T00:00:00Z' if i == 6 else None})
EST = sum(q['est_input_tokens'] or 0 for q in QUEUE if q['status'] in ('queued', 'reading'))
RUN_STATE = {'active': {'id': uid(8800), 'mode': 'read', 'model': 'claude-opus-5-5', 'status': 'active', 'parallel': 2, 'files_total': 6, 'started_at': '2026-12-14T08:00:00Z', 'finished_at': None, 'stop_reason': None, 'queued': 4, 'reading': 1, 'waiting': 1},
             'last': {'id': uid(8799), 'mode': 'count', 'status': 'done', 'parallel': 2, 'files_total': 6, 'started_at': '2026-12-13T18:00:00Z', 'finished_at': '2026-12-13T18:02:00Z', 'stop_reason': None},
             'counts': {s: sum(1 for q in QUEUE if q['status'] == s) for s in ('done', 'queued', 'reading', 'failed')}, 'cost_micro': 68300,
             'est_input_tokens': EST, 'est_model': 'claude-opus-5-5', 'est_cost_micro': EST * 4}
def ri(n, kind, sev, player=None, contract=None, f=None, data=None, status='open', note=None):
    pl = next((r for r in SQUAD if r['player_id'] == player), None)
    return {'id': uid(9500 + n), 'kind': kind, 'severity': sev, 'status': status, 'player_id': player, 'player_name': pl and pl['full_name'], 'team_name': pl and pl['team_name'],
            'contract_id': contract, 'file_id': f and f['id'], 'file_name': f and f['name'], 'data': data or {}, 'decision': None if status == 'open' else ('done' if status == 'done' else 'dismiss'),
            'note': note, 'decided_by': None if status == 'open' else U, 'decided_at': None if status == 'open' else '2026-12-13T20:00:00Z', 'first_seen': '2026-12-13T18:00:00Z', 'last_seen': '2026-12-14T08:00:00Z'}
C = CONTRACTS
SH1, SH2 = 'רשימות שחקנים לדוגמה 2026-27.xls · נוער', 'משכורות לדוגמה.xls · שחקנים'
REVIEW = [
    ri(1, 'payment_overdue', 'high', C[2]['player_id'], C[2]['id'], data={'balance_agorot': 320000, 'months_behind': 4, 'due_to_date_agorot': 320000, 'paid_agorot': 0}),
    ri(2, 'doc_differs', 'high', C[1]['player_id'], C[1]['id'], CFILES[1], {'field': 'monthly_agorot', 'value': '2000', 'norm': '200000', 'confidence': 'medium', 'binding': False, 'shown': '175000', 'decided_by': 'manual'}),
    ri(3, 'sheet_vs_doc', 'high', C[0]['player_id'], C[0]['id'], CFILES[0], {'field': 'monthly_agorot', 'shown': '150000', 'decided_by': 'document', 'values': [{'value': '1400', 'norm': '140000', 'origin': SH2}]}),
    ri(4, 'paid_no_contract', 'high', C[4]['player_id'], C[4]['id'], data={'paid_agorot': 180000, 'months': 3}),
    ri(5, 'doc_minor_unsigned', 'high', C[1]['player_id'], None, CFILES[1], {'doc_kind': 'minor'}),
    ri(6, 'sheets_differ', 'medium', C[1]['player_id'], C[1]['id'], data={'field': 'season_total_agorot', 'values': [{'value': '15000', 'norm': '1500000', 'origin': SH1}, {'value': '17500', 'norm': '1750000', 'origin': SH2}]}),
    ri(7, 'doc_fill', 'medium', C[0]['player_id'], C[0]['id'], CFILES[0], {'field': 'starts_on', 'value': '2026-07-01', 'norm': '2026-07-01', 'confidence': 'low', 'binding': True}),
    ri(8, 'folder_unmatched', 'medium', data={'folder': 'חוזי נוער לדוגמה', 'player_folder': 'דוגמאי עידו - נגרע', 'files': 2,
       'candidates': [{'id': SQUAD[4]['player_id'], 'name': SQUAD[4]['full_name']}, {'id': SQUAD[12]['player_id'], 'name': SQUAD[12]['full_name']}]}),
    ri(9, 'signed_no_file', 'medium', C[6]['player_id'], C[6]['id'], data={'signed': True, 'sheet_has_contract': True}),
    ri(10, 'needs_contract', 'medium', C[3]['player_id'], C[3]['id']),
    ri(11, 'contract_ending', 'medium', C[5]['player_id'], C[5]['id'], data={'ends_on': '2027-02-28', 'ends_approx': True}),
    ri(12, 'doc_failed', 'low', CFILES[3]['player_id'], None, CFILES[3], {'error': 'http 400 invalid_request_error: the PDF is encrypted'}),
    ri(13, 'payment_differs', 'low', C[0]['player_id'], None, data={'month': '2026-09-01', 'sheet_agorot': 150000, 'manual_agorot': 140000}),
    ri(14, 'name_check', 'low', P0['player_id'], data={'name': P0['full_name']}),
    ri(15, 'needs_contract', 'medium', C[7]['player_id'], C[7]['id'], status='done', note='נשלח לחתימה'),
    ri(16, 'name_check', 'low', SQUAD[9]['player_id'], data={'name': SQUAD[9]['full_name']}, status='dismissed', note='השם נכון'),
    # stage 6b: more values of one document (taken together), and an option whose last day is near
    ri(17, 'doc_fill', 'medium', C[0]['player_id'], C[0]['id'], CFILES[0], {'field': 'pay_months', 'value': '10', 'norm': '10', 'confidence': 'medium', 'binding': True}),
    ri(18, 'doc_differs', 'high', C[0]['player_id'], C[0]['id'], CFILES[0], {'field': 'ends_on', 'value': '2028-06-30', 'norm': '2028-06-30', 'confidence': 'medium', 'binding': True, 'shown': '2027-05-31', 'decided_by': 'sheet'}),
    ri(19, 'option_deadline', 'medium', C1['player_id'], C1['id'], CFILES[0], {'deadline': (datetime.date.today() + datetime.timedelta(days=20)).isoformat(), 'by': 'club', 'text': 'עונה נוספת בתנאים של העונה האחרונה', 'binding': True}),
    # stage 9c: changes made in the system's workbooks (invented values; who saved the file: a display name only)
    ri(20, 'workbook_edit', 'medium', C[0]['player_id'], C[0]['id'], data={'edit_id': uid(9620), 'reason': 'edit', 'workbook': 'חוזים ושחקנים – נוער.xlsx', 'book': 'contracts', 'field': 'monthly_agorot',
       'workbook_value': '160000', 'system_value': '150000', 'base_value': '150000', 'edited_by': 'דנה כספים', 'edited_at': '2026-12-14T09:30:00Z'}),
    ri(21, 'workbook_edit', 'high', C[1]['player_id'], C[1]['id'], data={'edit_id': uid(9621), 'reason': 'both', 'workbook': 'חוזים ושחקנים – נוער.xlsx', 'book': 'contracts', 'field': 'ends_on',
       'workbook_value': '2028-06-30', 'system_value': '2028-05-31', 'base_value': '2027-05-31', 'edited_by': 'דנה כספים', 'edited_at': '2026-12-14T09:30:00Z'}),
    ri(22, 'workbook_edit', 'medium', C[2]['player_id'], C[2]['id'], data={'edit_id': uid(9622), 'reason': 'invalid', 'workbook': 'חוזים ושחקנים – נערים א על.xlsx', 'book': 'contracts', 'field': 'monthly_agorot',
       'raw': 'אלף וחמש מאות', 'why': 'number', 'system_value': '80000', 'base_value': '80000', 'edited_by': 'מאמן לדוגמה', 'edited_at': '2026-12-13T17:05:00Z'}),
    ri(23, 'workbook_edit', 'high', None, None, data={'edit_id': uid(9623), 'reason': 'structure', 'workbook': 'חוזים ושחקנים – נערים א מערב.xlsx', 'book': 'contracts',
       'problems': [{'deleted': 1}, {'cells': 2, 'examples': [{'row': SQUAD[3]['full_name'], 'column': 'שם השחקן'}]}], 'edited_by': 'כספים לדוגמה', 'edited_at': '2026-12-13T12:00:00Z'}),
    ri(24, 'workbook_pay_edit', 'medium', C[4]['player_id'], C[4]['id'], data={'edit_id': uid(9624), 'reason': 'lower', 'workbook': 'תשלומים – 2026-27.xlsx', 'book': 'payments', 'field': 'paid_agorot',
       'month': '2026-10-01', 'workbook_value': '200000', 'system_value': '300000', 'base_value': '300000', 'edited_by': 'דנה כספים', 'edited_at': '2026-12-14T09:31:00Z'}),
    ri(25, 'workbook_pay_edit', 'medium', C[6]['player_id'], C[6]['id'], data={'edit_id': uid(9625), 'reason': 'edit', 'workbook': 'תשלומים – 2026-27.xlsx', 'book': 'payments', 'field': 'paid_agorot',
       'month': '2026-12-01', 'workbook_value': '100000', 'edited_by': 'דנה כספים', 'edited_at': '2026-12-14T09:31:00Z'}),
]
OPEN = [r for r in REVIEW if r['status'] == 'open']
REVIEW_COUNTS = {'total': len(OPEN), 'by_kind': {k: sum(1 for r in OPEN if r['kind'] == k) for k in {r['kind'] for r in OPEN}},
                 'by_severity': {v: sum(1 for r in OPEN if r['severity'] == v) for v in ('high', 'medium', 'low')}}

# stage 6b: the clauses read from the files, and the dates that need a decision (invented clubs and sums)
def dplus(n): return (datetime.date.today() + datetime.timedelta(days=n)).isoformat()
def cl(n, c, kind, f=None, binding=True, status='open', **kw):
    pl = next(r for r in SQUAD if r['player_id'] == c['player_id'])
    row = {'id': uid(9700 + n), 'contract_id': c['id'], 'season_label': '2026/27', 'player_id': c['player_id'], 'player_name': pl['full_name'], 'team_name': pl['team_name'],
           'file_id': f and f['id'], 'file_name': f and f['name'], 'kind': kind, 'amount_agorot': None, 'pct': None, 'deadline': None, 'starts_on': None, 'ends_on': None,
           'counter_club': None, 'direction': None, 'by': None, 'text': None, 'data': {}, 'binding': binding, 'source': 'document', 'status': status, 'note': None,
           'status_at': None, 'updated_at': '2026-12-14T08:00:00Z', 'days_left': None}
    row.update(kw)
    d = row['deadline'] or row['ends_on']
    if d and kind in ('option', 'loan'): row['days_left'] = (datetime.date.fromisoformat(d) - datetime.date.today()).days
    return row
CLAUSES = [
    cl(1, C1, 'option', CFILES[0], by='club', deadline=dplus(20), text='עונה נוספת בתנאים של העונה האחרונה', data={'exists': True}),
    cl(2, C1, 'release', CFILES[0], amount_agorot=25000000),
    cl(3, C1, 'sell_on', CFILES[0], pct=15, text='15% מכל מכירה עתידית, עד 200,000 ₪'),
    cl(4, C1, 'minutes', CFILES[0], pct=40),
    cl(5, C1, 'bonus', CFILES[0], text='500 ₪ על כל שער בליגה'),
    cl(6, C1, 'option', CFILES[2], binding=False, status='used', by='player', deadline=dplus(-30), note='הודענו לשחקן'),
    cl(7, C[2], 'loan', None, direction='in', counter_club='מכבי לדוגמה', starts_on='2026-08-01', ends_on=dplus(45), amount_agorot=500000,
       data={'from_club': 'מכבי לדוגמה', 'to_club': 'הפועל חדרה', 'recall': 'אפשר להחזיר בחלון ינואר', 'buy_option': '150,000 ₪ עד סוף העונה'}),
    cl(8, C[3], 'loan', None, binding=False, direction='out', counter_club='הפועל דוגמה עילית', starts_on='2026-07-15', ends_on=dplus(-8),
       data={'from_club': 'הפועל חדרה', 'to_club': 'הפועל דוגמה עילית', 'recall': None, 'buy_option': None}),
    cl(9, C[4], 'loan', None, starts_on='2026-09-01', ends_on=dplus(160), data={'from_club': 'בני דוגמה', 'to_club': 'עירוני לדוגמה', 'recall': None, 'buy_option': None}),
    cl(10, C[5], 'release', None, amount_agorot=8000000, text='סכום השחרור יורד ב‑10% בכל עונה'),
]
def dl(kind, days, c, sev=None, f=None, clause=None, **data):
    pl = next(r for r in SQUAD if r['player_id'] == c['player_id'])
    s = sev or ('overdue' if days < 0 else 'high' if days <= 30 else 'medium' if days <= 90 else 'low')
    return {'kind': kind, 'on_date': dplus(days), 'days_left': days, 'severity': s, 'player_id': c['player_id'], 'player_name': pl['full_name'], 'team_name': pl['team_name'],
            'contract_id': c['id'], 'file_id': f and f['id'], 'file_name': f and f['name'], 'clause_id': clause, 'data': data}
DEADLINES = sorted([
    dl('loan_end', -8, C[3], f=None, clause=uid(9708), direction='out', counter_club='הפועל דוגמה עילית', binding=False),
    dl('contract_end', -14, C[5], ends_approx=True),
    dl('option', 20, C1, f=CFILES[0], clause=uid(9701), by='club', text='עונה נוספת בתנאים של העונה האחרונה', binding=True),
    dl('contract_end', 0, C[7], ends_approx=False),
    dl('loan_end', 45, C[2], clause=uid(9707), direction='in', counter_club='מכבי לדוגמה', binding=True),
    dl('loan_end', 160, C[4], clause=uid(9709), direction=None, counter_club=None, binding=True),
    dl('contract_end', 75, C[3], ends_approx=False),
    dl('contract_end', 200, C[0], ends_approx=True), dl('contract_end', 200, C[6], ends_approx=False), dl('contract_end', 230, C[8], ends_approx=False),
], key=lambda r: (r['days_left'] >= 0, r['on_date'], r['player_name']))

# stage 7: notifications of every type, read and unread (invented players; no sum is stored, the balance comes from the finding)
NOW = datetime.datetime.now(datetime.timezone.utc)
def ago(**kw): return (NOW - datetime.timedelta(**kw)).isoformat()
def nt(n, type_, grp, sev, when, data=None, player=None, route='/review', read=False):
    pl = next((r for r in SQUAD if r['player_id'] == player), None)
    return {'id': uid(9900 + n), 'type': type_, 'grp': grp, 'severity': sev, 'data': data or {}, 'route': route, 'player_id': player,
            'player_name': pl and pl['full_name'], 'created_at': when, 'read_at': when if read else None}
NOTIFS = [
    nt(1, 'review.new_high', 'review', 'high', ago(minutes=3), {'kind': 'paid_no_contract'}, C[4]['player_id']),
    nt(13, 'sync.changes', 'system', 'low', ago(minutes=20), {'n': 3, 'queued': 1, 'waiting': 2}, route='/sync'),
    nt(2, 'payment.overdue', 'payments', 'high', ago(minutes=40), {'months_behind': 4, 'repeat': 0, 'balance_agorot': 320000}, C[2]['player_id'], f"/payments?player={C[2]['player_id']}"),
    nt(3, 'contract.ending', 'contracts', 'medium', ago(hours=2), {'days': 30, 'threshold': 30, 'ends_on': dplus(30), 'approx': False}, C[5]['player_id'], f"/contracts/{C[5]['id']}"),
    nt(4, 'option.deadline', 'contracts', 'high', ago(hours=5), {'days': 14, 'threshold': 14, 'deadline': dplus(14), 'by': 'club'}, C1['player_id'], '/deadlines'),
    nt(5, 'document.missing', 'documents', 'high', ago(hours=9), {'kind': 'doc_minor_unsigned', 'doc_kind': 'minor'}, C[1]['player_id']),
    nt(6, 'review.daily', 'review', 'low', ago(days=1, hours=2), {'n': 6, 'day': dplus(-1)}, read=True),
    nt(7, 'mismatch.document', 'documents', 'medium', ago(days=1, hours=5), {'kind': 'doc_differs', 'field': 'monthly_agorot', 'doc': '200000', 'shown': '175000'}, C[1]['player_id'], read=True),
    nt(8, 'loan.ending', 'contracts', 'medium', ago(days=2), {'days': 7, 'threshold': 7, 'ends_on': dplus(7), 'direction': 'in'}, C[2]['player_id'], '/transfers', read=True),
    nt(9, 'payment.overdue', 'payments', 'high', ago(days=3), {'months_behind': 2, 'repeat': 1, 'balance_agorot': 160000}, C[7]['player_id'], f"/payments?player={C[7]['player_id']}", read=True),
    nt(10, 'reading.done', 'system', 'low', ago(days=4), {'total': 9, 'read': 7, 'failed': 2}, route='/documents', read=True),
    nt(11, 'system.error', 'system', 'high', ago(days=5), {'what': 'push', 'devices': 1}, route='/notifications', read=True),
    nt(14, 'sync.error', 'system', 'high', ago(days=6), {'code': 'err.sync_auth', 'graph': 'AADSTS7000215', 'times': 3}, route='/sync', read=True),
    nt(12, 'contract.ending', 'contracts', 'medium', ago(days=12), {'days': 0, 'threshold': 0, 'ends_on': dplus(-12), 'approx': True}, C[3]['player_id'], f"/contracts/{C[3]['id']}", read=True),
]
NTYPES = [('review.new_high', 'review', 'high', True, True), ('review.daily', 'review', 'low', True, False), ('contract.ending', 'contracts', 'medium', True, True),
          ('option.deadline', 'contracts', 'high', True, True), ('loan.ending', 'contracts', 'medium', True, True), ('payment.overdue', 'payments', 'high', True, True),
          ('document.missing', 'documents', 'high', True, True), ('mismatch.document', 'documents', 'medium', True, False), ('reading.done', 'system', 'low', True, False), ('system.error', 'system', 'high', True, True),
          ('sync.error', 'system', 'high', True, True), ('sync.changes', 'system', 'low', True, False)]
NPREFS = [{'type': c, 'grp': g, 'severity': sv, 'sort': i, 'in_app': ia, 'push': (pu if c != 'review.daily' else True), 'in_app_default': ia, 'push_default': pu} for i, (c, g, sv, ia, pu) in enumerate(NTYPES)]
NDEFAULTS = [{'type': c, 'grp': g, 'severity': sv, 'sort': i, 'admin_only': g == 'system', 'in_app': ia, 'push': (pu if c != 'mismatch.document' else True), 'in_app_type': ia, 'push_type': pu} for i, (c, g, sv, ia, pu) in enumerate(NTYPES)]
PUSH_DEVICES = [{'id': uid(9990), 'endpoint': 'https://fcm.googleapis.com/fcm/send/bench-1', 'label': 'Android · Chrome', 'created_at': ago(days=3), 'last_ok_at': ago(hours=1), 'failed_at': None}]

# stage 8: the assistant: a conversation with a block of every kind, one with failures, and a month of AI usage
T1, T2, T3 = uid(9601), uid(9602), uid(9603)
THREADS = [{'id': T1, 'title': 'מה ההתחייבות שלנו לעונה לפי קבוצה?', 'created_at': ago(hours=3), 'updated_at': ago(minutes=12)},
           {'id': T2, 'title': 'למי שולם פחות ממה שמגיע לו?', 'created_at': ago(days=1), 'updated_at': ago(days=1)},
           {'id': T3, 'title': 'איך רושמים תשלום?', 'created_at': ago(days=4), 'updated_at': ago(days=4)}]
P2_ = SQUAD[1]
AI_TABLE = {'kind': 'table', 'title': 'יתרות לפי שחקן', 'columns': [{'key': 'full_name', 'label': 'שחקן', 'unit': 'text'}, {'key': 'team_name', 'label': 'קבוצה', 'unit': 'text'},
             {'key': 'due_to_date_agorot', 'label': 'הגיע מועדו', 'unit': 'agorot'}, {'key': 'paid_agorot', 'label': 'שולם', 'unit': 'agorot'}, {'key': 'balance_agorot', 'label': 'יתרה', 'unit': 'agorot'}, {'key': 'ends_on', 'label': 'סיום חוזה', 'unit': 'date'}],
            'rows': [[r['full_name'], r['team_name'], 600000 - i * 40000, 450000 - i * 50000, 150000 + i * 10000, f'2027-0{1 + i % 6}-28'] for i, r in enumerate(SQUAD[:9])],
            'player_ids': [r['player_id'] for r in SQUAD[:9]], 'link_col': 0, 'cut': False}
AI_MSGS = [
    {'id': uid(9611), 'thread_id': T1, 'role': 'user', 'text': 'מה ההתחייבות שלנו לעונה לפי קבוצה?', 'blocks': [], 'error': None, 'cost_micro': 0, 'created_at': ago(minutes=14)},
    {'id': uid(9612), 'thread_id': T1, 'role': 'assistant', 'error': None, 'cost_micro': 61200, 'created_at': ago(minutes=13),
     'text': f"ההתחייבות לעונה 2026/27 היא **₪ 1,284,500**, ומתוכה כבר הגיע מועדם של ₪ 512,000.\n\n- הנוער מחזיקה את החלק הגדול ביותר.\n- הכי הרבה חייבים ל-[{P2_['full_name']}](player:{P2_['player_id']}).",
     'blocks': [
        {'kind': 'stat', 'title': 'העונה במבט אחד', 'items': [{'label': 'התחייבות העונה', 'value': 128450000, 'unit': 'agorot'}, {'label': 'הגיע מועדו', 'value': 51200000, 'unit': 'agorot'},
                                                             {'label': 'שולם', 'value': 46350000, 'unit': 'agorot'}, {'label': 'שחקנים בחוזה', 'value': 38, 'unit': 'number'}]},
        {'kind': 'bar', 'title': 'התחייבות לפי קבוצה', 'unit': 'agorot', 'items': [{'label': t['name'], 'value': v, 'player_id': None} for t, v in zip(TEAMS, [61000000, 32000000, 18500000, 11200000, 5745000])]},
        AI_TABLE,
        {'kind': 'rank', 'title': 'הכי הרבה חייבים להם', 'unit': 'agorot', 'items': [{'label': r['full_name'], 'value': 320000 - i * 45000, 'player_id': r['player_id']} for i, r in enumerate(SQUAD[:5])]},
        {'kind': 'line', 'title': 'תשלומים לפי חודש', 'unit': 'agorot', 'items': [{'label': m, 'value': v, 'player_id': None} for m, v in zip(PAY_MONTHS, [11800000, 12100000, 11950000, 10400000, 2100000, 0, 0, 0, 0, 0])]},
     ]},
    {'id': uid(9621), 'thread_id': T2, 'role': 'user', 'text': 'למי שולם פחות ממה שמגיע לו?', 'blocks': [], 'error': None, 'cost_micro': 0, 'created_at': ago(days=1, minutes=5)},
    {'id': uid(9622), 'thread_id': T2, 'role': 'assistant', 'text': '', 'blocks': [], 'error': 'no_credit', 'cost_micro': 0, 'created_at': ago(days=1, minutes=4)},
    {'id': uid(9623), 'thread_id': T2, 'role': 'user', 'text': 'ננסה שוב: למי שולם פחות?', 'blocks': [], 'error': None, 'cost_micro': 0, 'created_at': ago(days=1, minutes=2)},
    {'id': uid(9624), 'thread_id': T2, 'role': 'assistant', 'text': '', 'blocks': [], 'error': 'busy', 'cost_micro': 0, 'created_at': ago(days=1, minutes=1)},
]
TABLES.update({'assistant_threads': THREADS, 'assistant_messages': AI_MSGS})
MONTH0 = datetime.date.today().replace(day=1)
USAGE = {'month': MONTH0.isoformat(), 'target_usd': 50, 'total_micro': 41800000, 'percent': 83.6, 'calls': 214, 'questions': 57,
         'by_kind': {'doc': 27300000, 'assistant': 14500000},
         'by_day': [{'day': (MONTH0 + datetime.timedelta(days=d)).isoformat(), 'doc': (d % 5) * 900000, 'assistant': 300000 + (d % 3) * 250000} for d in range(min(datetime.date.today().day, 28))],
         'by_user': [{'user_id': U, 'name': 'משתמש בדיקה', 'micro': 9100000, 'calls': 120}, {'user_id': uid(50), 'name': 'כספים לדוגמה', 'micro': 5400000, 'calls': 61}],
         'months': [{'month': MONTH0.isoformat(), 'total_micro': 41800000}, {'month': (MONTH0 - datetime.timedelta(days=1)).replace(day=1).isoformat(), 'total_micro': 22100000}]}

# stage 9a: the SharePoint sync in three states (connected with runs, not set up, failing); the page picks one by ?bench=
def srun(n, mode, trig, status, mins, new=0, ch=0, rm=0, up=0, dur=None, code=None, graph=None):
    st = ago(minutes=mins)
    return {'id': uid(8100 + n), 'kind': 'manual' if trig == 'files' else 'auto', 'mode': mode, 'trigger': trig, 'status': status, 'started_at': st, 'finished_at': None if status == 'running' else st,
            'files_seen': 88, 'files_new': new, 'files_changed': ch, 'files_removed': rm, 'files_uploaded': up, 'duration_ms': dur, 'error': code, 'error_code': code, 'graph_code': graph}
SYNC_SET = {'host': 'haderafc.sharepoint.com', 'site_path': '', 'library': 'Documents', 'folder': 'Hadera System', 'every_minutes': 15, 'auto_read_per_day': 10, 'auto': True, 'write': True, 'workbook_edits': 'review'}
STEPS_OK = [{'step': 'token', 'ok': True, 'code': None}, {'step': 'site', 'ok': True, 'code': None}, {'step': 'folder', 'ok': True, 'code': None}]
SYNC_RUNS = [srun(1, 'sync', 'clock', 'ok', 6, 2, 1, 0, 3, 8400), srun(2, 'sync', 'clock', 'ok', 21, 0, 0, 0, 0, 2100), srun(3, 'sync', 'person', 'partial', 52, 61, 0, 0, 61, 99000, 'err.sync_budget'),
             srun(4, 'sync', 'clock', 'ok', 45, 27, 0, 1, 27, 71000), srun(5, 'check', 'person', 'ok', 60, dur=1900), srun(6, 'sync', 'files', None, 60 * 26, 88, 0, 0, 88)]
# stage 9c: the system's own workbooks (invented names); who saved a file last is a display name only
WB_NAMES = ['חוזים ושחקנים – בוגרים.xlsx', 'חוזים ושחקנים – נוער.xlsx', 'חוזים ושחקנים – נערים א על.xlsx', 'חוזים ושחקנים – נערים א מערב.xlsx', 'תשלומים – 2026-27.xlsx']
def wbk(i, state, written=30, read=None, by=None, pending=0, err=None):
    return {'key': f'k{i}', 'kind': 'payments' if WB_NAMES[i].startswith('תשלומים') else 'contracts', 'name': WB_NAMES[i], 'state': state, 'written_at': ago(minutes=written) if written else None,
            'read_at': ago(minutes=read) if read else None, 'last_modified_by': by, 'last_modified_at': ago(minutes=read) if read else None, 'skips': 1 if state == 'locked' else 0, 'last_error': err, 'pending': pending}
WB_ON = {'folder': 'Hadera Next', 'names': WB_NAMES, 'list': [wbk(0, 'written'), wbk(1, 'edited', 21, 7, 'דנה כספים', 3), wbk(2, 'written', 52), wbk(3, 'locked', 60 * 24, 40, 'מאמן לדוגמה'), wbk(4, 'written', 6, 6, 'Hadera Next Sync')]}
WB_FAIL = {'folder': 'Hadera Next', 'names': WB_NAMES, 'list': [wbk(0, 'damaged', 90, 15, 'כספים לדוגמה', 1), wbk(1, 'error', 90, err='err.workbook_write'), wbk(4, 'missing', 120)]}
SYNC_STATUS = {
    'on': {'connection': 'ok', 'set_up': True, 'missing': [], 'not_set_up_at': None, 'last_ok_at': ago(minutes=6), 'last_sync_at': ago(minutes=6), 'last_manual_at': ago(hours=26),
           'last_error_code': None, 'last_graph_code': None, 'fail_streak': 0, 'last_check': STEPS_OK, 'checked_at': ago(minutes=60), 'running': None,
           'next_run_at': ago(minutes=-9), 'can_edit': True, 'settings': SYNC_SET, 'read_today': 7, 'read_waiting': 2, 'runs': SYNC_RUNS, 'workbooks': WB_ON},
    'off': {'connection': 'not_configured', 'set_up': False, 'missing': ['tenant', 'secret'], 'not_set_up_at': ago(minutes=12), 'last_ok_at': None, 'last_sync_at': None, 'last_manual_at': ago(hours=26),
            'last_error_code': 'err.sync_not_set_up', 'last_graph_code': None, 'fail_streak': 0, 'last_check': [{'step': 'token', 'ok': False, 'code': 'err.sync_not_set_up'}, {'step': 'site', 'ok': None, 'code': None}, {'step': 'folder', 'ok': None, 'code': None}],
            'checked_at': ago(minutes=12), 'running': None, 'next_run_at': ago(minutes=-48), 'can_edit': True, 'settings': dict(SYNC_SET, auto=False, write=False), 'read_today': 0, 'read_waiting': 0,
            'workbooks': {'folder': 'Hadera Next', 'names': WB_NAMES, 'list': []},
            'runs': [srun(7, 'check', 'person', 'not_set_up', 12, dur=400, code='err.sync_not_set_up'), SYNC_RUNS[-1]]},
    'failing': {'connection': 'error', 'set_up': True, 'missing': [], 'not_set_up_at': None, 'last_ok_at': ago(hours=3), 'last_sync_at': ago(hours=3), 'last_manual_at': ago(hours=26),
                'last_error_code': 'err.sync_auth', 'last_graph_code': 'AADSTS7000215', 'fail_streak': 4,
                'last_check': [{'step': 'token', 'ok': False, 'code': 'err.sync_auth'}, {'step': 'site', 'ok': None, 'code': None}, {'step': 'folder', 'ok': None, 'code': None}], 'checked_at': ago(minutes=20),
                'running': {'id': uid(8199), 'mode': 'sync', 'trigger': 'clock', 'started_at': ago(minutes=1), 'files_seen': 34, 'files_uploaded': 5, 'steps': None},
                'next_run_at': None, 'can_edit': True, 'settings': dict(SYNC_SET, workbook_edits='apply'), 'read_today': 10, 'read_waiting': 4, 'workbooks': WB_FAIL,
                'runs': [srun(9, 'sync', 'clock', 'failed', 15 * i, dur=1200, code='err.sync_auth', graph='AADSTS7000215') for i in range(1, 5)] + SYNC_RUNS[:3]},
}

# stage 9b: the reports, worked out here from the same invented fixtures as the screens (the database does it for real)
def _team_sort(name): return next((t['sort'] for t in TEAMS if t['name'] == name), 100000)
def _head(report, title, team=None, season=True, filters=None):
    tn = next((t['name'] for t in TEAMS if t['id'] == team), None)
    return {'report': report, 'title': title, 'club': 'הפועל חדרה', 'season_id': S if season else None, 'season': '2026/27' if season else None, 'team_id': team, 'team': tn,
            'filters': filters or {}, 'generated_at': NOW.isoformat(), 'today': TODAY, 'by': 'משתמש בדיקה',
            'file_name': f"הפועל חדרה - {title} - {tn or 'כל הקבוצות'} - {TODAY}"}
def _by_team(rows, keys, count=None):
    out = {}
    for r in rows:
        x = out.setdefault(r.get('team'), {k: 0 for k in keys} | ({count: 0} if count else {}))
        for k in keys: x[k] += r.get(k) or 0
        if count: x[count] += 1
    return [dict(team=k, **v) for k, v in sorted(out.items(), key=lambda kv: (_team_sort(kv[0]), kv[0] or ''))]
def report(name, f):
    team = f.get('team'); tn = next((t['name'] for t in TEAMS if t['id'] == team), None)
    keep = lambda r: not tn or r.get('team_name', r.get('team')) == tn
    if name == 'contracts':
        rows = [{'player': c['full_name'], 'team': c['team_name'], 'state': c['state'], 'origin': c['origin'], 'starts_on': c['starts_on'], 'ends_on': c['ends_on'], 'ends_approx': c['ends_approx'],
                 'monthly_agorot': c['monthly_agorot'], 'pay_months': c['pay_months'], 'season_total_agorot': c['season_total_agorot'], 'signed': c['signed'], 'has_file': c['documents'] > 0} for c in CONTRACTS if keep(c)]
        teams = [{'team': x['team'], 'contracts': x['n'], 'monthly_agorot': x['monthly_agorot'], 'season_total_agorot': x['season_total_agorot'], 'signed': x['signed'], 'with_file': x['with_file']}
                 for x in _by_team([dict(r, signed=1 if r['signed'] else 0, with_file=1 if r['has_file'] else 0) for r in rows], ['monthly_agorot', 'season_total_agorot', 'signed', 'with_file'], 'n')]
        tot = {'contracts': len(rows), 'monthly_agorot': sum(r['monthly_agorot'] or 0 for r in rows), 'season_total_agorot': sum(r['season_total_agorot'] or 0 for r in rows),
               'signed': sum(1 for r in rows if r['signed']), 'with_file': sum(1 for r in rows if r['has_file'])}
        return {'head': _head(name, 'חוזים לפי קבוצה', team, filters={'season': S, 'team': team}), 'rows': rows, 'teams': teams, 'totals': tot}
    lo, hi = f.get('from') or '0000', f.get('to') or '9999'
    cells = [(p, m) for p in PAY if keep(p) for m in p['months'] if lo <= m['month'] <= hi]
    if name == 'pay_schedule':
        due = [(p, m) for p, m in cells if (m['due'] or 0) > 0]
        months = sorted({m['month'] for _, m in due})
        rows = []
        for p in PAY:
            c = {m['month']: m['due'] for q, m in due if q is p}
            if c: rows.append({'player': p['full_name'], 'team': p['team_name'], 'cells': c, 'total': sum(c.values())})
        teams = {}
        for r in rows:
            x = teams.setdefault(r['team'], {'team': r['team'], 'cells': {}, 'total': 0})
            for k, v in r['cells'].items(): x['cells'][k] = x['cells'].get(k, 0) + v
            x['total'] += r['total']
        tc = {mo: sum(m['due'] for _, m in due if m['month'] == mo) for mo in months}
        return {'head': _head(name, 'לוח תשלומים חודשי', team, filters={'season': S, 'team': team, 'from': f.get('from'), 'to': f.get('to')}), 'months': months, 'rows': rows,
                'teams': sorted(teams.values(), key=lambda x: _team_sort(x['team'])), 'totals': {'cells': tc, 'total': sum(tc.values()), 'players': len(rows)}}
    if name == 'paid_vs_due':
        rows = []
        for p in PAY:
            ms = [m for q, m in cells if q is p]
            if not ms: continue
            sd = sum(m['due'] or 0 for m in ms); td = sum(m['due'] or 0 for m in ms if m['due_on'] and m['due_on'] <= TODAY); pd = sum(m['paid'] or 0 for m in ms)
            b = td - pd; mo = p['monthly_agorot']
            rows.append({'player': p['full_name'], 'team': p['team_name'], 'monthly_agorot': mo, 'season_due_agorot': sd, 'due_to_date_agorot': td, 'paid_agorot': pd, 'balance_agorot': b,
                         'months_behind': -(-b // mo) if b > 0 and mo else 0})
        keys = ['season_due_agorot', 'due_to_date_agorot', 'paid_agorot', 'balance_agorot']
        teams = _by_team([dict(r, open_agorot=max(r['balance_agorot'], 0), owing=1 if r['balance_agorot'] > 0 else 0) for r in rows], keys + ['open_agorot', 'owing'], 'players')
        tot = {k: sum(r[k] for r in rows) for k in keys} | {'players': len(rows), 'open_agorot': sum(max(r['balance_agorot'], 0) for r in rows), 'owing': sum(1 for r in rows if r['balance_agorot'] > 0)}
        return {'head': _head(name, 'שולם מול מגיע', team, filters={'season': S, 'team': team, 'from': f.get('from'), 'to': f.get('to')}), 'rows': rows, 'teams': teams, 'totals': tot}
    if name == 'liabilities':
        st = []
        for p in PAY:
            if not keep(p): continue
            pool = sum(m['paid'] or 0 for m in p['months']); cum = 0
            for m in sorted(p['months'], key=lambda m: m['month']):
                d = m['due'] or 0; o = d - min(d, max(0, pool - cum)); cum += d
                st.append((p['team_name'], m['month'], d, m['paid'] or 0, o, m['due_on']))
        months = sorted({x[1] for x in st})
        due_on = lambda mo: min([x[5] for x in st if x[1] == mo and x[5]] or [f"{int(mo[:4]) + (mo[5:7] == '12')}-{int(mo[5:7]) % 12 + 1:02d}-09"])
        cell = lambda xs: {'due': sum(x[2] for x in xs), 'paid': sum(x[3] for x in xs), 'open': sum(x[4] for x in xs)}
        teams = []
        for tname in sorted({x[0] for x in st}, key=lambda n: (_team_sort(n), n or '')):
            xs = [x for x in st if x[0] == tname]
            teams.append({'team': tname, 'cells': {mo: cell([x for x in xs if x[1] == mo]) for mo in months if any(x[1] == mo for x in xs)}, **cell(xs)})
        tot = {'cells': {mo: cell([x for x in st if x[1] == mo]) for mo in months}, **cell(st), 'open_past': sum(x[4] for x in st if due_on(x[1]) < TODAY)}
        fc = [{'season': '2027/28', 'due': 5420000, 'players': 3, 'teams': [{'team': 'נוער', 'due': 3750000, 'players': 2}, {'team': 'נערים א על', 'due': 1670000, 'players': 1}]}]
        return {'head': _head(name, 'התחייבויות לעונה ותחזית', team, filters={'season': S, 'team': team}), 'months': [{'month': mo, 'due_on': due_on(mo), 'past': due_on(mo) < TODAY} for mo in months],
                'teams': teams, 'totals': tot, 'forecast': fc}
    if name == 'deadlines':
        rows = [{'kind': d['kind'], 'on_date': d['on_date'], 'days_left': d['days_left'], 'severity': d['severity'], 'player': d['player_name'], 'team': d['team_name'], 'by': d['data'].get('by'),
                 'text': d['data'].get('text'), 'direction': d['data'].get('direction'), 'counter_club': d['data'].get('counter_club'), 'ends_approx': d['data'].get('ends_approx'),
                 'binding': d['data'].get('binding'), 'file_name': d['file_name']} for d in DEADLINES if keep(d)]
        cnt = lambda k, v: sum(1 for r in rows if r[k] == v)
        return {'head': _head(name, 'אופציות ומועדים', team, season=False, filters={'team': team}), 'rows': rows,
                'totals': {'count': len(rows), 'by_severity': {s: cnt('severity', s) for s in ('overdue', 'high', 'medium', 'low')}, 'by_kind': {k: cnt('kind', k) for k in ('contract_end', 'option', 'loan_end')}}}
    if name == 'missing':
        have = {c['player_id'] for c in CONTRACTS}
        nc = [{'player': r['full_name'], 'team': r['team_name'], 'status': r['status']} for r in SQUAD if r['player_id'] not in have and keep(r)][:9]
        snf = [{'player': c['full_name'], 'team': c['team_name'], 'signed': c['signed'], 'sheet_has_contract': c['sheet_has_contract']} for c in CONTRACTS if (c['signed'] or c['sheet_has_contract']) and c['documents'] == 0 and keep(c)]
        mu = [{'player': C[1]['full_name'], 'team': C[1]['team_name'], 'doc_kind': 'minor', 'file_name': CFILES[1]['name']}] if keep(C[1]) else []
        return {'head': _head(name, 'שחקנים בלי חוזה ומסמכים חסרים', team, filters={'season': S, 'team': team}), 'no_contract': nc, 'signed_no_file': snf, 'minor_unsigned': mu,
                'totals': {'no_contract': len(nc), 'signed_no_file': len(snf), 'minor_unsigned': len(mu)}}
    if name == 'review':
        rows = [{'kind': r['kind'], 'severity': r['severity'], 'player': r['player_name'], 'team': r['team_name'], 'file_name': r['file_name'], 'first_seen': r['first_seen'], 'last_seen': r['last_seen'],
                 'data': {k: v for k, v in r['data'].items() if k != 'candidates'}} for r in OPEN if keep(r)]
        rows.sort(key=lambda r: ({'high': 0, 'medium': 1, 'low': 2}[r['severity']], r['kind']))
        return {'head': _head(name, 'פריטים פתוחים לבדיקה', team, season=False, filters={'team': team}), 'rows': rows,
                'totals': {'total': len(rows), 'by_kind': {k: sum(1 for r in rows if r['kind'] == k) for k in {r['kind'] for r in rows}},
                           'by_severity': {v: sum(1 for r in rows if r['severity'] == v) for v in ('high', 'medium', 'low') if any(r['severity'] == v for r in rows)}}}
    raise KeyError(name)
def payments_summary(body):
    # the stand-in of payments_summary: the same figures as the reports above (paid_vs_due per player, liabilities per month)
    ids = body.get('p_players'); keep = (lambda p: p['player_id'] in ids) if ids is not None else (lambda p: True)
    pv = report('paid_vs_due', {}); li = report('liabilities', {})
    names = {p['full_name'] for p in PAY if keep(p)}
    rows = [r for r in pv['rows'] if r['player'] in names]
    sel = [p for p in PAY if keep(p)]
    st = []
    for p in sel:
        pool = sum(m['paid'] or 0 for m in p['months']); cum = 0
        for m in sorted(p['months'], key=lambda m: m['month']):
            d = m['due'] or 0; o = d - min(d, max(0, pool - cum)); cum += d
            st.append((p['team_name'], m['month'], d, m['paid'] or 0, o))
    mo = {m['month']: m for m in li['months']}
    months = [{'month': k, 'due': sum(x[2] for x in st if x[1] == k), 'paid': sum(x[3] for x in st if x[1] == k), 'open': sum(x[4] for x in st if x[1] == k),
               'due_on': mo[k]['due_on'], 'past': mo[k]['past']} for k in sorted({x[1] for x in st})]
    teams = [{'team': t, 'cells': {m['month']: {'due': sum(x[2] for x in st if x[0] == t and x[1] == m['month']), 'paid': 0, 'open': 0} for m in months},
              'due': sum(x[2] for x in st if x[0] == t), 'paid': sum(x[3] for x in st if x[0] == t), 'open': sum(x[4] for x in st if x[0] == t)} for t in sorted({x[0] for x in st}, key=lambda n: n or '')]
    nxt = sorted({m['due_on'] for p in sel for m in p['months'] if (m['due'] or 0) > 0 and m['due_on'] and m['due_on'] >= TODAY})
    tot = {'players': len(rows), 'season_due_agorot': sum(r['season_due_agorot'] for r in rows), 'due_to_date_agorot': sum(r['due_to_date_agorot'] for r in rows),
           'paid_agorot': sum(r['paid_agorot'] for r in rows), 'balance_agorot': sum(r['balance_agorot'] for r in rows), 'open_agorot': sum(max(r['balance_agorot'], 0) for r in rows),
           'owing': sum(1 for r in rows if r['balance_agorot'] > 0), 'remaining_agorot': sum(max(0, r['season_due_agorot'] - r['paid_agorot']) for r in rows),
           'monthly_agorot': sum(p['monthly_agorot'] or 0 for p in sel), 'due': sum(x[2] for x in st), 'paid': sum(x[3] for x in st), 'open': sum(x[4] for x in st),
           'open_past': sum(m['open'] for m in months if m['past'])}
    return {'today': TODAY, 'season_id': S, 'team_id': None, 'team': None, 'totals': tot, 'months': months, 'teams': teams,
            'next': {'on': nxt[0], 'total': sum(m['due'] or 0 for p in sel for m in p['months'] if m['due_on'] == nxt[0] and (m['due'] or 0) > 0)} if nxt else None}

def report_empty(name, f):
    r = report(name, f)
    for k in ('rows', 'no_contract', 'signed_no_file', 'minor_unsigned', 'teams', 'months', 'forecast'):
        if k in r: r[k] = []
    return r
RPC = {'my_access': [{'area': a, 'level': 2} for a in AREAS], 'role_matrix': ROLE_MATRIX, 'squad_list': SQUAD, 'contracts_list': CONTRACTS, 'touch_last_seen': None, 'tour_seen': None,
       'payments_table': PAY, 'payment_add': uid(39999), 'payment_delete': None, 'payments_build': {'payments': 37},
       'review_list': REVIEW, 'review_counts': REVIEW_COUNTS, 'review_decide': {'id': uid(9501), 'status': 'done'}, 'review_build': {'found': 16, 'gone': 0},
       'doc_queue': QUEUE, 'doc_run_state': RUN_STATE, 'doc_run_request': {'run_id': uid(8800), 'mode': 'read', 'status': 'active', 'parallel': 2, 'files_total': 6, 'added': 6}, 'doc_run_stop': None,
       'contract_draft_save': {'id': uid(5001), 'seq': 1, 'title': DRAFTS[0]['title']}, 'contract_draft_issue': None, 'contract_draft_delete': None,
       'deadlines_list': DEADLINES, 'clauses_list': CLAUSES, 'clause_set_status': {'id': uid(9701), 'status': 'used'}, 'review_decide_many': 3,
       'notifications_list': NOTIFS, 'notifications_unread': sum(1 for n in NOTIFS if not n['read_at']), 'notification_read': None, 'notifications_read_all': 5,
       'notification_prefs_get': NPREFS, 'notification_pref_set': {'type': 'review.daily', 'in_app': True, 'push': True}, 'notification_defaults_get': NDEFAULTS, 'notification_defaults_set': None,
       'push_devices': PUSH_DEVICES, 'push_public_key': 'B' + 'A' * 86, 'push_subscribe': uid(9990), 'push_unsubscribe': True, 'push_test': 1,
       'invite_info': {'state': 'ok', 'username': 'bench', 'full_name': 'משתמש בדיקה', 'club': 'הפועל חדרה'},
       'sync_status': SYNC_STATUS['on'], 'sync_request': {'status': 'started', 'run_id': uid(8199)}, 'sync_check': {'status': 'started', 'run_id': uid(8199)}, 'sync_settings_set': SYNC_SET,
       'apply_once': {'status': 'applied', 'result': None},
       'ai_usage_summary': USAGE, 'ai_budget_set': {'target_usd': 50}, 'assistant_thread_rename': None, 'assistant_thread_delete': None}
def jwt():
    b = lambda o: base64.urlsafe_b64encode(json.dumps(o).encode()).decode().rstrip('=')
    return f"{b({'alg': 'HS256', 'typ': 'JWT'})}.{b({'sub': U, 'role': 'authenticated', 'exp': int(time.time()) + 86400 * 30})}.bench"
AUTH_USER = {'id': U, 'aud': 'authenticated', 'role': 'authenticated', 'email': 'bench@users.haderanext.app', 'app_metadata': {}, 'user_metadata': {}, 'created_at': '2026-12-01T10:00:00Z'}
SESSION = {'access_token': jwt(), 'token_type': 'bearer', 'expires_in': 86400 * 30, 'expires_at': int(time.time()) + 86400 * 30, 'refresh_token': 'bench', 'user': AUTH_USER}
SCREENS = [('overview', '/'), ('users', '/users'), ('players', '/players'), ('player', f"/players/{P0['player_id']}"), ('squads', '/squads'), ('settings', '/settings'),
           ('files', '/files'), ('sync', '/sync'), ('sync-off', '/sync?bench=off'), ('sync-failing', '/sync?bench=failing'), ('sync-wb-confirm', '/sync?bench=off', 'wbconfirm'), ('documents', '/documents'), ('contracts', '/contracts'), ('contract', f"/contracts/{C1['id']}"), ('contract-drafts', '/contracts/drafts'), ('contract-draft', f"/contracts/drafts/{uid(5001)}"),
           ('contract-draft-new', f"/contracts/drafts/new?player={P0['player_id']}"), ('payments', '/payments'), ('liabilities', '/liabilities'), ('review', '/review'),
           ('review-select', '/review', 'select'), ('review-bulk', '/review', 'bulk'), ('deadlines', '/deadlines'), ('transfers', '/transfers'),
           ('notifications', '/notifications'), ('notif-list-off', '/notifications', 'push:off'), ('notif-list-blocked', '/notifications', 'push:blocked'), ('notif-prefs-off', '/notifications?tab=prefs', 'push:off'), ('notif-prefs-on', '/notifications?tab=prefs', 'push:on'),
           ('notif-prefs-blocked', '/notifications?tab=prefs', 'push:blocked'), ('notif-prefs-unsupported', '/notifications?tab=prefs', 'push:unsupported'),
           ('notif-defaults', '/notifications?tab=defaults'), ('bell', '/', 'bell'), ('bell-review', '/review', 'bell'), ('soon-attendance', '/attendance'),
           ('reports', '/reports'), ('reports-schedule', '/reports?r=pay_schedule'), ('reports-paid', f"/reports?r=paid_vs_due&team={TEAMS[1]['id']}&from=2026-08-01&to=2026-11-01"),
           ('reports-liabilities', '/reports?r=liabilities'), ('reports-deadlines', '/reports?r=deadlines'), ('reports-missing', '/reports?r=missing'), ('reports-review', '/reports?r=review'),
           ('reports-empty', '/reports?r=contracts&bench=empty'), ('payments-offline', '/payments', 'offline'),
           ('assistant', f'/assistant?thread={T1}'), ('assistant-empty', '/assistant'), ('assistant-fail', f'/assistant?thread={T2}'), ('ai-usage', '/assistant?tab=usage'),
           # user types: the Users screen's form (a new user of a scoped type, before and after its scope; a team manager's edit) and what each type lands on
           ('users-new', '/users', 'newuser'), ('users-new-scope', '/users', 'newscope'), ('users-edit-tm', '/users', 'edittm'),
           ('as-board', '/?bench=as_board'), ('as-mgr', '/?bench=as_dept_manager'), ('as-coach', '/?bench=as_coach'), ('as-scout', '/?bench=as_scout'),
           ('as-sporting', '/?bench=as_sporting'), ('as-tm', '/?bench=as_team_manager'), ('as-medical', '/?bench=as_medical'),
           ('as-scout-deadlines', '/deadlines?bench=as_scout'), ('as-coach-squads', '/squads?bench=as_coach'), ('as-coach-player', f"/players/{SQUAD[0]['player_id']}?bench=as_coach"),
           ('as-tm-player', f"/players/{SQUAD[1]['player_id']}?bench=as_team_manager"), ('as-scout-contracts', '/contracts?bench=as_scout')]
async def act(pg, what):
    """What a screen does before its picture: the review list in selection mode, or its window of values taken together."""
    if what == 'select':
        await pg.get_by_role('button', name='בחירה של כמה פריטים').click()
        boxes = pg.locator('[role=checkbox]')
        for i in (0, 2, 3): await boxes.nth(i).click()
    elif what == 'wbconfirm':
        await pg.get_by_role('switch', name='חוברות Excel של המערכת').click()
    elif what == 'bell':
        await pg.locator('[data-tour=bell]:visible').first.click()
    elif what == 'bulk':
        await pg.get_by_role('button', name=re.compile('לאמץ את כל הערכים מהמסמך הזה')).first.click()
    elif what in ('newuser', 'newscope'):
        await pg.get_by_role('button', name='משתמש חדש').first.click(); await pg.wait_for_timeout(300)
        await pg.get_by_role('radio', name=re.compile('^מנהל מחלקה')).click()
        if what == 'newscope': await pg.get_by_role('checkbox', name=re.compile('מחלקת נוער')).click()
    elif what == 'edittm':
        await pg.locator('tr', has_text='tm1').get_by_role('button', name='עריכה').click()
    elif what == 'offline':
        # the screens were read online (their copies are kept, their code is loaded); then the network goes and the
        # payments screen is opened again: it shows the kept copy, the line that says from when, and the banner
        go = lambda path: pg.evaluate(f"history.pushState({{}}, '', '{path}'); dispatchEvent(new PopStateEvent('popstate'))")
        await go('/review'); await pg.wait_for_timeout(900)
        await go('/payments'); await pg.wait_for_timeout(700)
        await pg.context.set_offline(True)
        await go('/review'); await pg.wait_for_timeout(400)
        await go('/payments'); await pg.wait_for_timeout(900)
    await pg.wait_for_timeout(300)
# the push card in each state: the browser's Push API faked before the page loads (the bench blocks service workers)
PUSH_FAKE = """(() => { const st = '%s';
  if (st === 'unsupported') { Object.defineProperty(window, 'PushManager', { value: undefined, configurable: true }); return }
  const perm = st === 'blocked' ? 'denied' : st === 'on' ? 'granted' : 'default';
  if (!window.Notification) window.Notification = function () {};
  Object.defineProperty(window.Notification, 'permission', { get: () => perm, configurable: true });
  if (!window.PushManager) window.PushManager = function () {};
  const sub = st === 'on' ? { endpoint: 'https://fcm.googleapis.com/fcm/send/bench-1', toJSON: () => ({ keys: {} }), unsubscribe: async () => true } : null;
  const reg = { pushManager: { getSubscription: async () => sub } };
  if (!navigator.serviceWorker) Object.defineProperty(navigator, 'serviceWorker', { value: { addEventListener() {}, removeEventListener() {} }, configurable: true });
  Object.defineProperty(navigator.serviceWorker, 'getRegistration', { value: async () => reg, configurable: true });
})()"""
PUBLIC = [('login', '/login'), ('welcome', '/welcome/bench-token')]
# the fixture variant of the screen being taken (screens are taken one after another): ?bench=<variant> in its address
BENCH = {'variant': 'on'}

async def as_role(route, name, who, q):
    """The database's answers for someone of another type: what his rights and his teams give him, nothing else."""
    lv = as_access(who); deps, teams = AS[who]
    mine = {t['id'] for t in TEAMS if t['id'] in teams or t['department_id'] in deps} if deps or teams else {t['id'] for t in TEAMS}
    pl = {r['player_id'] for r in SQUAD if r['team_id'] in mine}
    async def js(o): await route.fulfill(status=200, content_type='application/json', body=json.dumps(o)); return True
    if name == 'rpc/my_access': return await js(lv)
    if name == 'profiles' and q.get('id', [''])[0] == 'eq.' + U:
        one = dict(PROFILE, role=who, department_ids=deps, team_ids=teams)
        return await js(one if 'vnd.pgrst.object' in (route.request.headers.get('accept') or '') else [one])
    if name == 'rpc/squad_list': return await js([r for r in SQUAD if r['player_id'] in pl] if lv['players'] else [])
    if name == 'rpc/deadlines_list':
        if not lv['deadlines']: return await js([])
        rows = [r for r in DEADLINES if r['player_id'] in pl]
        if not lv['contracts']: rows = [dict(r, contract_id=None, file_id=None, file_name=None, clause_id=None, data={}) for r in rows]
        return await js(rows)
    if name == 'rpc/review_counts' and not lv['review']: return await js({'total': 0, 'by_severity': {}})
    if name in ('player_private', 'player_guardians') and not lv['private']: return await js(None if 'vnd.pgrst.object' in (route.request.headers.get('accept') or '') else [])
    if name in ('players', 'team_players') and q.get('player_id', q.get('id', [''])) [0][3:] not in pl and ('id' in q or 'player_id' in q):
        return await js(None if 'vnd.pgrst.object' in (route.request.headers.get('accept') or '') else [])
    return None

async def answer(route):
    req = route.request
    u = urlparse(req.url); q = parse_qs(u.query)
    if '/auth/v1/' in u.path:
        return await route.fulfill(status=200, content_type='application/json', body=json.dumps(AUTH_USER if u.path.endswith('/user') else SESSION))
    if '/functions/v1/' in u.path:
        # the assistant answers with lines of JSON: a start, a step, the saved answer
        lines = [{'t': 'start', 'thread_id': T1}, {'t': 'step', 'step': 'query'}, {'t': 'done', 'thread_id': T1, 'message': AI_MSGS[1]}]
        return await route.fulfill(status=200, content_type='application/x-ndjson', body=''.join(json.dumps(x) + '\n' for x in lines))
    name = u.path.split('/rest/v1/')[1]
    who = BENCH['variant'][3:] if BENCH['variant'].startswith('as_') else None
    if who:
        if await as_role(route, name, who, q): return
    if name.startswith('rpc/'):
        out = RPC.get(name[4:])
        if name == 'rpc/sync_status':
            out = SYNC_STATUS.get(BENCH['variant'], out)
        if name in ('rpc/report_run', 'rpc/report_export'):
            body = json.loads(req.post_data or '{}')
            out = (report_empty if BENCH['variant'] == 'empty' else report)(body.get('p_report'), body.get('p_filters') or {})
        if name == 'rpc/payments_summary':
            out = payments_summary(json.loads(req.post_data or '{}'))
        if name == 'rpc/contracts_summary':
            out = {'totals': report('contracts', {})['totals'], 'today': TODAY}
        if name == 'rpc/clauses_list':
            arg = json.loads(req.post_data or '{}').get('p_contract')
            if arg: out = [k for k in out if k['contract_id'] == arg]
        return await route.fulfill(status=200, content_type='application/json', body=json.dumps(out))
    rows = TABLES.get(name, [])
    for k, v in q.items():
        if v[0].startswith('eq.'): rows = [r for r in rows if str(r.get(k)).lower() == v[0][3:].lower()]
        if v[0] == 'is.null': rows = [r for r in rows if r.get(k) is None]
    if req.method == 'HEAD':
        return await route.fulfill(status=200, headers={'content-range': f'0-0/{len(rows)}'})
    if req.method != 'GET': return await route.fulfill(status=200, content_type='application/json', body='[]')
    one = 'vnd.pgrst.object' in (req.headers.get('accept') or '')
    return await route.fulfill(status=200, content_type='application/json', headers={'content-range': f'0-{max(len(rows) - 1, 0)}/{len(rows)}'}, body=json.dumps((rows[0] if rows else None) if one else rows))

# ── what stays in view: a long season (40+ players in the pay table) and the checks after scrolling ──────────────
# Every player of the squad gets a pay line (the plans above, in turn), so the payments screen really scrolls.
for _n, _r in enumerate([r for r in SQUAD if r['player_id'] not in {p['player_id'] for p in PAY}]):
    _monthly, _paid = PLANS[_n % len(PLANS)]
    _months = []
    for _i, _mo in enumerate(PAY_MONTHS):
        _x = _paid.get(_i, {})
        _rows = [{'id': uid(40000 + _n * 100 + _i * 10 + k), 'amount': a, 'paid_on': f'{_mo[:8]}2{k}', 'note': _x.get('note')} for k, a in enumerate(_x.get('rows', []))]
        _manual = sum(e['amount'] for e in _rows) if _rows else None
        _sh = _x.get('sheet')
        if _monthly is None and _manual is None and _sh is None: continue
        _months.append({'month': _mo, 'due': _monthly, 'due_on': due_on(_mo) if _monthly else None, 'paid': _manual if _manual is not None else _sh, 'sheet': _sh, 'manual': _manual, 'rows': _rows})
    PAY.append({'player_id': _r['player_id'], 'full_name': _r['full_name'], 'last_name': _r['full_name'].split(' ', 1)[1], 'team_name': _r['team_name'], 'contract_id': None,
                'monthly_agorot': _monthly, 'pay_months': 10 if _monthly else None, 'season_due_agorot': sum(m['due'] or 0 for m in _months),
                'due_to_date_agorot': sum(m['due'] or 0 for m in _months if m['due_on'] and m['due_on'] <= TODAY), 'paid_agorot': sum(m['paid'] or 0 for m in _months), 'months': _months})

# The screens taken a second time after scrolling (phone and desktop): the page to its end, the widest table frame to
# its middle and to its far end sideways; then a picture of the window (<screen>-<size>-scrolled.png) and the checks.
# totals: the table must keep a totals row in view (where the screen has a table at that size).
SCROLLED = {'payments': {'totals': True}, 'liabilities': {'totals': True}, 'reports-liabilities': {'totals': True}, 'reports-schedule': {'totals': True},
            'reports-paid': {'totals': True}, 'players': {}, 'contracts': {}, 'users': {}, 'files': {}, 'contract-drafts': {}, 'sync': {}, 'ai-usage': {},
            'review': {}, 'review-select': {}, 'deadlines': {}, 'transfers': {}, 'notifications': {}, 'documents': {}, 'overview': {}, 'squads': {}, 'settings': {},
            'player': {}, 'contract': {}, 'contract-draft': {}, 'assistant': {}, 'reports': {}, 'payments-offline': {}}
SCROLL_JS = """async () => {
  const wait = ms => new Promise(r => setTimeout(r, ms))
  const frames = [...document.querySelectorAll('.table-frame')].filter(f => f.getBoundingClientRect().width > 0)
  const frame = frames.sort((a, b) => (b.scrollWidth - b.clientWidth) * 10 + (b.scrollHeight - b.clientHeight) - ((a.scrollWidth - a.clientWidth) * 10 + (a.scrollHeight - a.clientHeight)))[0] || null
  scrollTo(0, document.documentElement.scrollHeight)
  await wait(150)
  if (frame) {
    frame.scrollIntoView({ block: 'nearest' })
    await wait(100)
    frame.scrollTop = (frame.scrollHeight - frame.clientHeight) / 2
    frame.scrollLeft = -(frame.scrollWidth - frame.clientWidth)
    if (getComputedStyle(frame).direction !== 'rtl') frame.scrollLeft = frame.scrollWidth
  }
  await wait(350)
  return true
}"""
CHECK_JS = """(o) => {
  const H = innerHeight, W = innerWidth, bad = []
  const seen = el => { const r = el.getBoundingClientRect(); if (r.width < 1 || r.height < 1) return false
    const x = Math.min(Math.max(r.left + r.width / 2, 1), W - 2), y = Math.min(Math.max(r.top + Math.min(r.height / 2, 12), 1), H - 2)
    const hit = document.elementFromPoint(x, y); return !!hit && (el === hit || el.contains(hit)) }
  const inView = el => { const r = el.getBoundingClientRect(); return r.top >= -1 && r.bottom <= H + 1 }
  const h1 = document.querySelector('h1')
  if (!h1) bad.push('no title'); else if (!inView(h1) || !seen(h1)) bad.push('title not in view after scrolling')
  const head = document.querySelector('[data-page-head]')
  if (head && W < 640) { const hh = head.getBoundingClientRect().height, sum = head.querySelector('.filter-summary') ? 44 : 0
    if (hh > H * 0.17 + sum) bad.push(`frozen header too tall on a phone (${Math.round(hh)}px of ${H})`) }
  const frames = [...document.querySelectorAll('.table-frame')].filter(f => f.getBoundingClientRect().width > 0)
  const frame = frames.sort((a, b) => (b.scrollWidth - b.clientWidth) * 10 + (b.scrollHeight - b.clientHeight) - ((a.scrollWidth - a.clientWidth) * 10 + (a.scrollHeight - a.clientHeight)))[0] || null
  if (frame) {
    const fr = frame.getBoundingClientRect()
    if (frame.scrollWidth - frame.clientWidth > 2 && fr.bottom > H + 1) bad.push(`the table's sideways scroll is below the window (${Math.round(fr.bottom)}>${H})`)
    // a row is in view when the point at the middle of the frame, at the row's height, is the row
    // (a frozen row moves by its cells, so the cells are measured, not the row)
    const rowSeen = tr => { const x = fr.left + fr.width / 2
      const c = [...tr.children].find(c => { const r = c.getBoundingClientRect(); return r.left <= x && r.right >= x }) || tr.lastElementChild
      if (!c) return false
      const r = c.getBoundingClientRect(); if (r.top < -1 || r.bottom > H + 1) return false
      const hit = document.elementFromPoint(x, r.top + Math.min(r.height / 2, 12)); return !!hit && tr.contains(hit) }
    const thr = frame.querySelector('thead tr')
    if (thr && !rowSeen(thr)) bad.push('table header row not in view')
    const first = frame.querySelector('tbody tr > *:first-child')
    if (first && frame.scrollWidth - frame.clientWidth > 2) { const r = first.getBoundingClientRect()
      if (r.left < fr.left - 1 || r.right > fr.right + 1) bad.push('first column scrolled away sideways') }
    const tot = frame.querySelector('tfoot tr, tbody tr[data-total="all"]')
    if (o.totals && !tot) bad.push('no totals row in the table')
    if (o.totals && tot && !rowSeen(tot)) bad.push('totals row not in view')
  } else if (o.totals && W >= 640) bad.push('no table frame')
  const ban = document.querySelector('[data-tour="offline-bar"] [role="status"]')
  if (ban) { const r = ban.getBoundingClientRect(); if (r.bottom > 0 && r.top < H && !seen(ban)) bad.push('something covers the offline banner') }
  return bad
}"""
async def scrolled(pg, name, label):
    """The second picture of a screen, after scrolling, and what must still be in view. Returns the problems."""
    o = SCROLLED.get(name)
    if o is None or label not in ('phone', 'desktop'): return []
    await pg.evaluate(SCROLL_JS)
    await pg.screenshot(path=f'{OUT}/{name}-{label}-scrolled.png')
    return await pg.evaluate(CHECK_JS, o)

async def main():
    import os; os.makedirs(OUT, exist_ok=True)
    only = sys.argv[2].split(',') if len(sys.argv) > 2 else None
    bad = []
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
        for label, w, h in SIZES:
            for signed, screens in ((True, SCREENS), (False, PUBLIC)):
                ctx = await b.new_context(viewport={'width': w, 'height': h}, service_workers='block', locale='he-IL', has_touch=w < 900)
                await ctx.route(re.compile(r'.*/(rest|auth|functions)/v1/.*'), answer)
                if signed: await ctx.add_init_script(f"for (const k of ['sb-127-auth-token','sb-localhost-auth-token']) localStorage.setItem(k, {json.dumps(json.dumps(SESSION))})")
                for name, path, *todo in screens:
                    if only and name not in only: continue
                    pg = await ctx.new_page(); errs = []
                    pg.on('console', lambda m, errs=errs: errs.append(m.text) if m.type == 'error' and 'accounts.google' not in m.text and 'ERR_' not in m.text else None)
                    pg.on('pageerror', lambda e, errs=errs: errs.append(str(e)))
                    if todo and todo[0].startswith('push:'): await pg.add_init_script(PUSH_FAKE % todo[0][5:])
                    vm = re.search(r'[?&]bench=(\w+)', path); BENCH['variant'] = vm.group(1) if vm else 'on'
                    await pg.goto(BASE + path); await pg.wait_for_timeout(900)
                    if todo and not todo[0].startswith('push:'): await act(pg, todo[0])
                    m = await pg.evaluate("""() => { const w = innerWidth; const wide = [...document.querySelectorAll('body *')].filter(e => { const r = e.getBoundingClientRect(); return r.width > 0 && (r.right > w + 1 || r.left < -1) && !e.closest('.scroll-x, [data-scroll-x], table') && getComputedStyle(e).position !== 'fixed' }).slice(0, 3).map(e => e.tagName + '.' + String(e.className).slice(0, 60));
                      const small = innerWidth < 900 ? [...document.querySelectorAll('a[href], button, select, input:not([type=hidden])')].filter(e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && r.height < 40 && !e.closest('table, .tap-auto, p, dd, .text-sm') }).slice(0, 4).map(e => e.tagName + ':' + (e.textContent || e.getAttribute('aria-label') || '').trim().slice(0, 24) + ':' + Math.round(e.getBoundingClientRect().height)) : [];
                      return { sw: document.documentElement.scrollWidth, w, wide, small, dir: document.documentElement.dir, text: document.body.innerText.length } }""")
                    await pg.screenshot(path=f'{OUT}/{name}-{label}.png', full_page=True)
                    stay = await scrolled(pg, name, label) if signed else []
                    if todo and todo[0] == 'offline': await ctx.set_offline(False)
                    problems = ([f"wider than the screen ({m['sw']}>{m['w']}) {m['wide']}"] if m['sw'] > m['w'] + 1 else []) + ([f"small tap targets {m['small']}"] if m['small'] else []) + ([f'console: {errs[:2]}'] if errs else []) + (['not right to left'] if m['dir'] != 'rtl' else []) + (['empty screen'] if m['text'] < 40 else []) + stay
                    print(('FAIL' if problems else 'ok  '), f'{name:16}{label:12}', ('[scrolled] ' if name in SCROLLED and label in ('phone', 'desktop') else '') + '; '.join(problems))
                    if problems: bad.append(name)
                    await pg.close()
                await ctx.close()
        await b.close()
    sys.exit(1 if bad else 0)
if __name__ == "__main__":
    asyncio.run(main())
