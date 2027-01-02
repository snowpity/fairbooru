"""Build one printable, clickable US Letter PDF per Fairbooru task."""
import os
import sys
from io import BytesIO
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image
from reportlab.lib.colors import HexColor
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont as ReportFont
from reportlab.pdfgen.canvas import Canvas
from reportlab.platypus import Paragraph

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / 'output/pdf'
REPOS = Path(os.environ.get('MARE_FAIR_REPOS', ROOT.parent))
THEME = ROOT / 'assets/static/css/fairbooru'
PONIES = REPOS / 'marefair.org/src/assets/mascots'
BALLOON = THEME / 'balloon.webp'
SITE = 'https://fairbooru.org'
JANNY = 'https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net/art'
INK, TEXT, MUTED = '#302043', '#3E3551', '#645876'
W, H = 612, 792

def register(name, family, weight):
    font = TTFont(THEME / f'{family}.woff2')
    instantiateVariableFont(font, {'wght': weight}, inplace=True)
    # ReportLab indexes faces by PostScript name. Keep both Nunito weights distinct.
    for entry in font['name'].names:
        if entry.nameID == 6:
            entry.string = f'{family}-{weight}'.encode(entry.getEncoding())
    font.flavor = None
    buf = BytesIO()
    font.save(buf)
    buf.seek(0)
    pdfmetrics.registerFont(ReportFont(name, buf))

def color(code):
    return HexColor(code)

def spot(c, x, y, r, fill):
    c.setFillColor(color(fill))
    c.circle(x, H-y, r, stroke=0, fill=1)

def sparkle(c, x, y, r, fill):
    path = c.beginPath()
    path.moveTo(x, H-y+r)
    for a,b in [(1,0),(0,-1),(-1,0),(0,1)]:
        path.curveTo(x, H-y, x, H-y, x+a*r, H-y+b*r)
    path.close()
    c.setFillColor(color(fill))
    c.drawPath(path, fill=1, stroke=0)

def text(c, x, y, value, face, size, fill=INK, limit=None):
    if limit:
        assert pdfmetrics.stringWidth(value, face, size) <= limit, value
    c.setFillColor(color(fill))
    c.setFont(face, size)
    c.drawString(x, H-y, value)

def art(c, file, x, top, w, h):
    with Image.open(file) as im:
        im.thumbnail((int(w * 2.6), int(h * 2.6)), Image.Resampling.LANCZOS)
        c.drawImage(ImageReader(im), x, H-top-h, w, h, preserveAspectRatio=True, mask='auto')

def note(c, x, y, width, string, height, size=12.4):
    p = Paragraph(string, ParagraphStyle('text', fontName='Body', fontSize=size,
                  leading=size*1.31, textColor=color(TEXT), splitLongWords=False))
    _, used = p.wrap(width, height)
    assert used <= height + .1, (string, used, height)
    p.drawOn(c, x, H-y-used)

def screen(c, name, x, y, width, height):
    f = HERE / 'screens' / (name + '.png')
    with Image.open(f) as image:
        w, h = image.size
    scale = min(width / w, height / h)
    a, b = w * scale, h * scale
    left, bottom = x + (width-a)/2, H-y-b/2
    c.setFillColor(color('#EEE8F3'))
    c.roundRect(left-4, bottom-6, a+10, b+8, 7, stroke=0, fill=1)
    c.setFillColor(color('#FFFFFF'))
    c.setStrokeColor(color('#DAD2E2'))
    c.setLineWidth(.75)
    c.roundRect(left-5, bottom-4, a+10, b+8, 7, stroke=1, fill=1)
    c.drawImage(str(f), left, bottom, a, b)

def make(slug, role, title, lead, pony, accent, pale, steps, tip, url=SITE, link='fairbooru.org'):
    if len(sys.argv) > 1 and slug not in sys.argv[1:]:
        return
    f = OUT / ('fairbooru-' + slug + '.pdf')
    c = Canvas(str(f), pagesize=(W, H), pageCompression=1, invariant=1)
    c.setTitle('Mare Fair | Fairbooru | ' + title)
    c.setAuthor('Mare Fair')
    c.setSubject(role + ' quick guide')
    c.setFillColor(color(pale))
    c.rect(0, H-130, W, 130, fill=1, stroke=0)
    # A paper cloud edge behind the mascot.
    for x, r in [(0,31),(51,26),(99,29),(153,32),(206,24),(251,28),(298,26),
                 (347,28),(399,31),(450,24),(493,28),(540,30),(587,24),(620,27)]:
        spot(c, x, 151, r, '#FFFFFF')
    art(c, BALLOON, 31, 10, 26, 36)
    text(c, 64, 33, 'MARE FAIR', 'Title', 14.5, '#B12850')
    text(c, 147, 33, '/', 'BodyBold', 13, MUTED)
    text(c, 161, 33, 'FAIRBOORU', 'Title', 14.5, INK)
    text(c, 274, 32, role.upper(), 'BodyBold', 10.8, accent, 176)
    text(c, 32, 77, title, 'Title', 36, INK, 433)
    text(c, 34, 102, lead, 'Body', 13.2, TEXT, 427)
    spot(c, 521, 70, 54, '#FFFFFF')
    for x, y, r, col in [(455,39,12,accent),(471,94,10,'#F5AA31'),(580,62,13,'#F5AA31'),
                          (560,24,8,accent),(594,88,5,accent)]:
        sparkle(c,x,y,r,col)
    art(c, PONIES / (pony+'.png'), 462, 3, 117, 137)
    for i,(heading,body,picture) in enumerate(steps):
        top = 145 + i*177
        if i:
            c.setStrokeColor(color('#DDD6E4'))
            c.setDash(2,3)
            c.line(33, H-top+5, 579, H-top+5)
            c.setDash()
        center = top + 83
        if isinstance(picture, str):
            screen(c, picture, 307, center, 266, 150)
        else:
            picture(c, center, accent, pale)
        spot(c, 46, top+29, 13, accent)
        text(c, 42, top+34, str(i+1), 'Title', 14.6, '#FFFFFF')
        text(c, 67, top+35, heading, 'Title', 18.3, INK, 225)
        note(c, 34, top+50, 252, body, 117)
    c.setFillColor(color(pale))
    c.roundRect(29, 45, 554, 63, 14, fill=1, stroke=0)
    sparkle(c, 51, 714, 14, accent)
    note(c, 73, 697, 495, tip, 48, size=11.8)
    text(c, 33, 773, 'MARE FAIR    /    FAIRBOORU', 'BodyBold', 9.3, MUTED)
    length = pdfmetrics.stringWidth(link, 'BodyBold', 11.5)
    text(c, 578-length, 773, link, 'BodyBold', 11.5, accent)
    c.linkURL(url, (572-length, 12, 586, 34), relative=0, thickness=0)
    c.showPage()
    c.save()
    print(f.name, f.stat().st_size//1024, 'KiB')

def navigation(c,y,accent,pale):
    screen(c, 'artist-nav', 307, y-36, 250, 83)
    screen(c, 'artwork-pages', 307, y+49, 250, 54)

def image_tags(c,y,accent,pale):
    screen(c, 'credit', 307, y-43, 266, 65)
    screen(c, 'tags', 307, y+39, 266, 72)

def image_actions(c,y,accent,pale):
    screen(c, 'download', 307, y-52, 266, 46)
    screen(c, 'confirm', 307, y+30, 266, 90)

def developer(c,y,accent,pale):
    screen(c,'developer-nav',307,y-64,266,25)
    screen(c,'developer-key',307,y+18,266,117)

def api(c,y,accent,pale):
    c.setFillColor(color(INK))
    c.roundRect(301, H-y-63, 278, 126, 11, fill=1, stroke=0)
    text(c,315,y-43,'PRIVATE PREVIEW', 'Title', 11, '#A9ECDD')
    text(c,315,y-27,'GET /api/developer/images?q=site-2027', 'Courier', 11, '#FFFFFF')
    text(c,315,y-12,'GET /api/developer/assets/moon-poster', 'Courier-Bold', 11, '#FFFFFF')
    text(c,315,y+3,'Authorization: Bearer <key>', 'Courier', 11, '#FFFFFF')
    text(c,315,y+28,'PUBLIC SITE  /  PIN VERSION 1', 'Title', 11, '#A9ECDD')
    text(c,315,y+45,'GET /api/v1/assets/moon-poster?v=1', 'Courier', 11, '#FFFFFF')

if __name__ == '__main__':
    OUT.mkdir(parents=True,exist_ok=True)
    register('Title','fredoka',620)
    register('Body','nunito-sans',480)
    register('BodyBold','nunito-sans',810)
    pdfmetrics.registerFontFamily('Body',normal='Body',bold='BodyBold')

    make('artists','Artists','Your first upload','Start with a file or a public Derpibooru post.','ff','#A52359','#FDE8F0',[
        ('Sign in to Fairbooru', '<b>Direct staff access</b> · Use Google Workspace right away. No email confirmation, new password or Janny login needed.<br/><b>External volunteers</b> · Open your invite within 72 hours. Set a name and unique password (12+ characters). Choose <b>Accept invitation</b>, then <b>Volunteer sign-in</b>.', 'google'),
        ('Choose your artwork', 'Click the <b>Submit</b> arrow. Choose <b>Upload a file</b> for one file or <b>Bulk import</b> for a folder. For <b>Import from Booru</b>, paste the post URL into <b>Image link</b>. Click <b>Fetch artwork</b>. Check the artist, sources and permission to reuse the art.', 'upload-choice'),
        ('Review and submit', 'Check the description. Add at least three tags, including a rating. Try <b>safe, moon, poster</b>. Click <b>Submit privately</b> for team review. To share with anyone, publishers can select <b>Public</b>, tick the confirmation and click <b>Publish artwork</b>.', 'publish')],
        '<b>Access through an Art role?</b> Sign in to Janny Tools first, then use the same Google account in Fairbooru. <b>Private is the default</b> for files and imports. With upload-only access, look for <b>Submission received</b> before closing the tab.', SITE+'/sessions/new','fairbooru.org/sessions/new')

    make('bulk','Uploaders','Bulk import','Bring in a folder. Let the art team finish the tags later.','ff','#176290','#E0F4FF',[
        ('Choose your files','Open <b>Submit</b>, then <b>Bulk import</b>. Drop files or a folder, including subfolders. Enter one <b>Shared tag</b> like <b>site-2027</b> and pick a <b>Batch rating</b>. Check each permanent name. Change individual ratings as needed.', 'bulk-picker'),
        ('Keep both or replace','Confirm permission and click <b>Import privately</b>. For a matching name, choose <b>Keep both</b> for a new asset or <b>Add version</b> to keep its ID. Identical files are skipped. If you can tag matches, check the public count first.', 'bulk-history'),
        ('Review the batch','Keep the tab open until transfers finish. Tag editors can open <b>Needs tagging</b>, check artist credit and restrictions, save at least three tags including the rating and click <b>Mark ready</b>. A publisher still needs to choose <b>Make public</b> and confirm.', 'bulk-review')],
        '<b>Interrupted?</b> On the same site and account, open <b>Resume a saved batch</b> and choose the original folder again. Processing continues after the tab closes. A private replacement leaves the published version in place.',SITE+'/images/bulk','fairbooru.org/images/bulk')

    make('artwork','Archive users','Find and tag artwork','Follow one little moon poster through the archive.','s','#5A409C','#EFEAFF',[
        ('Find a picture','Open <b>Tags</b> to browse OCs and artists first. Search <b>moon, poster</b> to match both tags. With access, try <b>private, moon</b>. A lock marks private art and a globe marks public art. For longer lists, pick a page or change <b>Per page</b> below the grid.',navigation),
        ('Check credits and tags','Open a thumbnail. Choose <b>View full size</b> or <b>Download</b> above the picture. For imports, find the artist and original links under <b>Credit and sources</b>. Select <b>artist:sample</b> for the same artist or <b>oc:moonbeam</b> for the same character.',image_tags),
        ('Set visibility','For <b>Needs tagging</b>, an editor checks credit, saves three or more tags including the rating and clicks <b>Mark ready</b>. A publisher can then choose <b>Make public</b> and <b>Confirm publication</b>. Use <b>Make private</b> on each version you want to withdraw.',image_actions)],
        '<b>Fix a tag?</b> With editing access, choose <b>Edit</b> beside <b>Tags</b>. Replace <b>moon</b> with <b>crescent moon</b>. Keep the rating and other tags, separated by commas. Click <b>Save tags</b>. Editing tags leaves visibility unchanged.', SITE+'/images','fairbooru.org/images')

    make('access','Art leads + admins','Manage team access','Open Art in Janny Tools. Check the site name before you start.','m','#086B73','#DEF6F4',[
        ('Choose staff','Search <b>Workspace staff</b> by name or email, or open a staff invitation and choose <b>Use Google instead</b>. Check permissions and confirm <b>Grant access</b>. Staff can sign in with Google right away. No email confirmation, Janny login or new password needed.','janny-staff'),
        ('Manage volunteers','For new or returning external artists, choose <b>Invite volunteer</b>. Enter their email, pick permissions and <b>Send invitation</b>.<br/>After they accept, use <b>Disable volunteer</b> under <b>Volunteers</b> to end access. Before then, use <b>Cancel invitation</b> under <b>Invitations</b>. Confirm to remove the row.','janny-roster'),
        ('Add a developer','Admins grant developer access separately. Open <b>Manage developers</b>, search by name or email, choose <b>Grant access</b> and confirm. They can view private art and create a read-only key. <b>Revoke access</b> ends developer access and disables the key.', 'janny-developers')],
        '<b>View private assets</b> reveals all private art. Only admins can grant publishing or deletion. <b>Revoke access</b> under <b>Workspace staff</b> removes direct permissions only. Access from roles and developer access stay in place.', JANNY,'Open Art in Janny Tools')

    make('developers','Website developers','Build with Fairbooru','Preview private art and use published versions on your website.','mm','#8F4224','#FFF0D8',[
        ('Sign in with Google','Sign in to Janny Tools with your <b>snowpity.org</b> or <b>marefair.org</b> account. Ask a Janny Tools admin for developer access. Open the <b>Developer portal</b> using the link below. Choose <b>Sign in</b>, then <b>Sign in with Google Workspace</b> with the same account.', 'developer-sign-in'),
        ('Set up a private preview',f'Choose <b>Generate API key</b>. Fairbooru shows it once. Save it as <b>FAIRBOORU_API_KEY</b> in your build server’s secrets. In <b>Quick start</b>, choose <b>Private preview</b>. Use your asset name or numeric asset ID in the <a href="{SITE}/account/developer#examples" color="#8F4224"><u>build scripts</u></a>.',developer),
        ('Choose a version','A preview follows the latest processed version. The public API follows the published version. Add <b>?v=1</b> to pin version 1. Fetch <b>image.asset.download</b> on <b>fairbooru.org</b>. Use <b>credit</b> to name artists and link sources and the original post.',api)],
        '<b>Protect your preview.</b> Send the key only to Fairbooru’s <b>/api/developer/</b> endpoints, including downloads. Keep preview files private. For public builds, use <b>/api/v1/assets/</b> without a key.',SITE+'/account/developer','fairbooru.org/account/developer')
