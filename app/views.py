from html import escape

def dashboard(events, customers):
    html = """<!doctype html><meta charset=utf-8><title>DEAPI</title>
    <style>body{font:17px system-ui;margin:5% auto;max-width:800px;color:#153449}
    button,input,select{padding:8px;margin:5px}form{border-bottom:1px solid #ddd}</style>
    <h1>DEAPI</h1><h2>Events</h2>"""
    for e in events:
        html += f"""<form method=post action="/admin/toggle">
        <input type=hidden name=eid value="{escape(e['id'])}">
        <button>{'Hide' if e['allowed'] else 'Publish'}</button>
        {escape(e['name'] or e['id'])}</form>"""
    html += """<h2>Customers</h2><form method=post action="/admin/create">
    <input required name=name placeholder=Name><input type=email name=email required placeholder=Email>
    <select name=plan><option>trial<option>basic<option>pro</select><button>Create key</button></form>"""
    for c in customers:
        html += f"""<form method=post action="/admin/customer/{c['id']}">
        {escape(c['name'])} / {escape(c['plan'])}
        <button name=action value=rotate>Rotate key</button>
        <button name=action value=revoke>Revoke</button></form>"""
    return html
