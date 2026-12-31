#!/usr/bin/env python3
"""A mock Canvas for Lectern's self-test. Token: test-token."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import sys
from urllib.parse import urlparse

ROOT = os.path.dirname(os.path.abspath(__file__))
TOKEN = "test-token"
HOST = "127.0.0.1"
PORT = int(sys.argv[1]) if __name__ == "__main__" and len(sys.argv) > 1 else 8765
BASE = f"http://{HOST}:{PORT}"


def read(name):
    with open(os.path.join(ROOT, name), encoding="utf-8") as f:
        return f.read()


def pdf_escape(text):
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def make_pdf(pages):
    """A tiny two-page PDF with text in it."""
    objs = ["<< /Type /Catalog /Pages 2 0 R >>"]
    kids = []
    next_id = 3
    page_ids = []
    content_ids = []
    for _ in pages:
        page_ids.append(next_id)
        content_ids.append(next_id + 1)
        next_id += 2
    font_id = next_id
    kids = " ".join(f"{i} 0 R" for i in page_ids)
    objs.append(f"<< /Type /Pages /Kids [{kids}] /Count {len(pages)} >>")
    streams = []
    for lines in pages:
        cmds = ["BT", "/F1 12 Tf", "50 740 Td"]
        for i, line in enumerate(lines):
            if i:
                cmds.append("0 -16 Td")
            cmds.append(f"({pdf_escape(line)}) Tj")
        cmds.append("ET")
        streams.append("\n".join(cmds))
    for pid, cid, stream in zip(page_ids, content_ids, streams):
        objs.append(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
            f"/Contents {cid} 0 R /Resources << /Font << /F1 {font_id} 0 R >> >> >>"
        )
        objs.append(f"<< /Length {len(stream.encode())} >>\nstream\n{stream}\nendstream")
    objs.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out = ["%PDF-1.4"]
    offsets = [0]
    for i, body in enumerate(objs, 1):
        offsets.append(sum(len(x) + 1 for x in out))
        out.append(f"{i} 0 obj\n{body}\nendobj")
    xref = sum(len(x) + 1 for x in out)
    out.append(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f ")
    for off in offsets[1:]:
        out.append(f"{off:010d} 00000 n ")
    out.append(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n")
    return "\n".join(out).encode()


SLIDES_PDF = make_pdf([
    [
        "Rotational kinematics",
        "moment of inertia parallel axis theorem angular velocity",
        "Jourawski shear stress torsion of circular shafts",
        "radius of gyration centroid polar moment",
    ],
    [
        "Rolling without slipping",
        "conservation of angular momentum gyroscope precession",
        "static friction kinetic friction rolling resistance",
        "instantaneous axis wheel rim contact point",
    ],
])


COURSES = [
    {
        "id": 101,
        "name": "Classical Mechanics",
        "course_code": "PHYS110",
        "workflow_state": "available",
        "syllabus_body": read("phys-syllabus.html"),
    },
    {
        "id": 102,
        "name": "General Chemistry",
        "course_code": "CHEM 100-01",
        "workflow_state": "available",
        "syllabus_body": read("chem-syllabus.html"),
    },
    {
        "id": 103,
        "name": "Old Seminar",
        "course_code": "HIST900",
        "workflow_state": "completed",
        "syllabus_body": "<p>archive notes</p>",
    },
]

FILES = {
    101: [
        {
            "id": 1,
            "display_name": "week-1.txt",
            "filename": "week-1.txt",
            "content-type": "text/plain",
            "size": 80,
            "url": f"{BASE}/files/phys-week.txt",
            "locked": False,
            "hidden": False,
        },
        {
            "id": 3,
            "display_name": "week-1.pdf",
            "filename": "week-1.pdf",
            "content-type": "application/pdf",
            "size": len(SLIDES_PDF),
            "url": f"{BASE}/files/week-1.pdf",
            "locked": False,
            "hidden": False,
        },
        {
            "id": 2,
            "display_name": "lecture.mp4",
            "filename": "lecture.mp4",
            "content-type": "video/mp4",
            "size": 80,
            "url": f"{BASE}/files/skip.mp4",
        },
    ],
    102: [],
}

PAGES = {
    101: [],
    102: [{"url": "week-1", "title": "Week 1"}],
}

PAGE_BODY = {
    (102, "week-1"): read("chem-page.html"),
}

DOWNLOADS = {
    "/files/phys-week.txt": ("text/plain", read("phys-week.txt").encode()),
    "/files/week-1.pdf": ("application/pdf", SLIDES_PDF),
}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        return

    def send(self, code, body, content_type="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authed(self):
        return self.headers.get("Authorization") == f"Bearer {TOKEN}"

    def do_GET(self):
        path = urlparse(self.path).path
        if path in DOWNLOADS:
            if not self.authed():
                return self.send(401, json.dumps({"message": "Invalid access token."}))
            kind, data = DOWNLOADS[path]
            return self.send(200, data, kind)
        if not self.authed():
            return self.send(401, json.dumps({"message": "Invalid access token."}))
        if path == "/api/v1/users/self":
            return self.send(200, json.dumps({"id": 7, "name": "Ada Lovelace"}))
        if path == "/api/v1/courses":
            slim = [{k: v for k, v in c.items() if k != "syllabus_body"} for c in COURSES]
            return self.send(200, json.dumps(slim))
        parts = path.strip("/").split("/")
        # /api/v1/courses/:id
        if len(parts) == 4 and parts[:3] == ["api", "v1", "courses"]:
            cid = int(parts[3])
            course = next((c for c in COURSES if c["id"] == cid), None)
            if not course:
                return self.send(404, json.dumps({"message": "not found"}))
            return self.send(200, json.dumps(course))
        if len(parts) == 5 and parts[:3] == ["api", "v1", "courses"] and parts[4] == "files":
            return self.send(200, json.dumps(FILES.get(int(parts[3]), [])))
        if len(parts) == 5 and parts[:3] == ["api", "v1", "courses"] and parts[4] == "pages":
            return self.send(200, json.dumps(PAGES.get(int(parts[3]), [])))
        if len(parts) == 6 and parts[:3] == ["api", "v1", "courses"] and parts[4] == "pages":
            body = PAGE_BODY.get((int(parts[3]), parts[5]))
            if body is None:
                return self.send(404, json.dumps({"message": "not found"}))
            return self.send(200, json.dumps({"url": parts[5], "body": body}))
        return self.send(404, json.dumps({"message": "not found"}))


if __name__ == "__main__":
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
