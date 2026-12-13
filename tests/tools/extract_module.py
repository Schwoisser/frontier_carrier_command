#!/usr/bin/env python3
"""Mechanically extract a module out of a god-file, and PROVE the move inert.

Used for RefactorPlan Phase 4 steps 6-16 (scripts/sim/{UnitFactory,WingCombat,
CarrierAuto,InsysJump,Projectiles,CombatResolution,EnemyAI,Fog}.gd and friends).

WHY THIS EXISTS
---------------
Moving 700 lines of lockstep sim code and reporting "the tests pass" is weak
evidence: the suite only covers what someone thought to assert. This tool
reduces "did the move change behaviour?" to a `diff`.

    forward:  lift bodies -> apply N enumerated rewrites -> write module
    inverse:  apply the inverse of those N rewrites -> must equal the parent commit

If the inverse is byte-identical, the only things that CAN have changed are the
edits you made by hand on top — and `prove` prints exactly those, so they can be
justified one by one in the module header. Every sim module in scripts/sim/
carries such a list.

This does NOT replace the test suite or the golden determinism fixture
(tests/fixtures/determinism_golden.json). It is the third leg: byte-identity
catches what tests don't cover, tests catch what byte-identity permits (the
hand edits), and the golden fixture catches lockstep-visible drift.

USAGE
-----
    scan   <Mod> <_f1,_f2,...>
        Seam report: lines moved, state members touched, outbound calls,
        constants, enums, and which functions are pure leaves (no `view` needed).
        Run this FIRST — it is how you decide whether a cluster is worth moving.

    emit   <Mod> <_f1,...> <body_out.gd> '["_pure_fn",...]'
        Writes the transformed bodies to body_out.gd and rewrites the source
        file in place, replacing each moved function with a one-line forwarder.

    prove  <Mod> <_f1,...> <module.gd> <inverse_out.gd> <NOTE> '{"var":"Type"}'
        Inverts the transforms and writes the reconstruction. Diff it against
        `git show HEAD:<source>`; byte-identical means inert. The JSON arg
        un-does hand-added `:=` annotations so they don't show as differences.

TRANSFORMS (and their inverses)
-------------------------------
  1. `func _name(`           <-> `static func name(view, `
  2. sibling calls `_name(`  <-> `Mod.name(view, `        (qualified: a
     de-underscored helper can bind to a Godot global -- see the `rotate_toward`
     incident in docs/conventions.md)
  3. `_identifier`           <-> `view._identifier`
  4. `CONST` / `Enum.`       <-> `view.CONST` / `view.Enum.`
  5. `self`                  <-> `view`   (faction-trait hook arguments)
  6. `queue_redraw()`        <-> `view.queue_redraw()`

Comment text is never rewritten, which is what makes the inverse exact.

TRAPS THIS TOOL HANDLES, learned the hard way
---------------------------------------------
  * A top-level `const`/`var` sitting BETWEEN two moved functions is swept into
    the extraction range and silently deleted from the source. `ranges()` backs
    the range end up past trailing declarations so they stay put.
  * `_UPPER_CASE` constants (`_SALT_PROJ_DMG`, `_GRID_BUCKET`) do not match the
    `_lower_case` member rule and must be listed as constants, or you get one
    parse error per name, one run at a time.
  * `const X = preload(...)` is a CLASS the module should preload itself, not a
    view constant -- never prefix those with `view.`.
  * A function whose only use of the view is passing `view` as a bare argument
    to a trait hook SCANS AS PURE but is not. `scan` checks hook arguments too.
  * `:=` cannot infer a type through an untyped `view` receiver. Those
    annotations are hand edits by necessity; pass them to `prove` so the diff
    stays honest.

LIMITATIONS -- read before trusting a green result
--------------------------------------------------
  * Byte-identity proves the TEXT round-trips. It does not prove name
    resolution is unchanged: GDScript binds `rotate_toward(...)` to a built-in
    global once the leading underscore is gone, with a byte-identical body.
    Transform 2's qualification is the mitigation; the suite is the check.
  * Static module state is NOT equivalent to view member state -- it is shared
    across instances. Scratch buffers must stay on the view (see
    CombatResolution's `_wcand*`).
  * Call ORDER within a tick is observable in a lockstep sim. This tool
    preserves textual order; it cannot tell you whether a reordering you make
    by hand is safe.
  * `prove` inverts ONE module against `HEAD`. It is a pre-commit check: run it
    between `emit` and the commit. Once a later extraction lands on top, the
    source no longer differs from its parent by this module alone and the proof
    must be reconstructed by inverting every module layered since -- so do not
    skip it and plan to "prove it later". There is no later.
  * An ALIGNED `var x   := ...` loses its padding when annotated, and the
    inverse restores a single space. When a step needs aligned annotations,
    prove against the raw emitted body (keep the `emit` output) and report the
    hand edits as a separate diff -- EnemyAI's header does exactly this.

SELF-TEST
---------
    F="_update_visibility,_vis_set_for,_vis_units_for,_last_known_for,_fog_hidden"
    python3 tests/tools/extract_module.py prove Fog "$F" scripts/sim/Fog.gd /tmp/x.gd \
      "# DEFINED in scripts/sim/Fog.gd (RefactorPlan Phase 4 step 13)." \
      '{"neb_mult2":"float","ping_r2":"float"}'
    diff <(git show 163c1a2^:scripts/ui/TacticalView.gd) /tmp/x.gd   # must be empty

Re-proving an already-committed step this way is how to check the tool still
works after editing it. It passes for step 13 (Fog) as written above.
"""

import re,sys,json,subprocess,subprocess
TV="scripts/ui/TacticalView.gd"
def load(p=TV): return open(p).read().split("\n")
def ranges(src):
    fn=[(re.match(r"func (_?\w+)\(",l).group(1),i) for i,l in enumerate(src)
        if re.match(r"func (_?\w+)\(",l)]
    fn.append(("<EOF>",len(src)))
    out={}
    for a,b in zip(fn,fn[1:]):
        e=b[1]
        while e>a[1]:
            while e>a[1] and (src[e-1].strip()=="" or src[e-1].lstrip().startswith("#")): e-=1
            if e>a[1] and re.match(r"^(const|var|@onready)",src[e-1]): e-=1; continue
            break
        out[a[0]]=(a[1],e)
    return out,set(x[0] for x in fn)
def split_comment(l):
    q=None; cut=len(l)
    for i,ch in enumerate(l):
        if q:
            if ch==q: q=None
        elif ch in "\"'": q=ch
        elif ch=="#": cut=i; break
    return l[:cut],l[cut:]
PRELOADS=set()
def consts_of(src):
    full="\n".join(src)
    PRELOADS.update(re.findall(r"^const (\w+)\s*=\s*preload",full,re.M))
    return set(re.findall(r"^const ([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?!preload)",full,re.M)) | \
           set(re.findall(r"^const ([A-Za-z_][A-Za-z0-9_]*)\s*:",full,re.M))
def enums_of(src):
    return set(re.findall(r"^enum (\w+)","\n".join(src),re.M))
def seam(src,rng,MOVE,allfn):
    body="\n".join(l for f in MOVE for l in src[rng[f][0]:rng[f][1]])
    names=set(re.findall(r"(?<![\w.])(_[a-z]\w*)",body))
    state=sorted(n for n in names if n not in MOVE and n not in allfn)
    calls=sorted(n for n in names if n not in MOVE and n in allfn)
    _c=consts_of(src)
    cs=sorted(c for c in _c-PRELOADS|set(re.findall(r"^var (_[A-Z][A-Z0-9_]*)","\n".join(src),re.M))
              if re.search(r"(?<![\w.])"+c+r"(?![\w])",body))
    es=sorted(e for e in enums_of(src) if re.search(r"(?<![\w.])"+e+r"\.",body))
    return state,calls,cs,es,sum(rng[f][1]-rng[f][0] for f in MOVE)

MOVE=sys.argv[3].split(",")
MOD=sys.argv[2]
src=load(); rng,allfn=ranges(src)
missing=[f for f in MOVE if f not in rng]
if missing: sys.exit("not found: %s"%missing)
state,calls,cs,es,n=seam(src,rng,MOVE,allfn)

# --- prove: invert the transforms and reconstruct the source -----------------
if sys.argv[1]=="prove":
    MODP, REF, NOTE = sys.argv[4], sys.argv[5], sys.argv[6]
    ANN=json.loads(sys.argv[7]) if len(sys.argv)>7 else {}
    tv=open(TV).read().split("\n")
    ref=subprocess.run(["git","show","HEAD:"+TV],capture_output=True,text=True).stdout.split("\n")
    full="\n".join(ref)
    CONSTS=set(re.findall(r"^const ([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?!preload)",full,re.M))
    CONSTS|=set(re.findall(r"^const ([A-Za-z_][A-Za-z0-9_]*)\s*:",full,re.M))
    CONSTS|=set(re.findall(r"^var (_[A-Z][A-Z0-9_]*)",full,re.M))
    ENUMS=set(re.findall(r"^enum (\w+)",full,re.M))
    mod=open(MODP).read().split("\n")
    mod=mod[next(i for i,l in enumerate(mod) if l.startswith("static func")):]
    def inv(lines):
        out=[]
        for l in lines:
            if l.lstrip().startswith("#"): out.append(l); continue
            code,com=split_comment(l)
            m=re.match(r"static func (\w+)\((?:view, |view)?(.*)$",code)
            if m: code="func _%s(%s"%(m.group(1),m.group(2))
            else:
                for v,ty in ANN.items():
                    # restores the canonical single space; an ALIGNED `var x   :=`
                    # cannot be recovered, so prove those against the raw emitted
                    # body instead (see EnemyAI in the module headers).
                    code=re.sub(r"(?<![\w.])var "+v+r": "+ty+r" = ",
                                "var %s := "%v, code)
                code=re.sub(r"(\.traits\.\w+\()view(?=[,)])",r"\1self",code)
                code=re.sub(r"(FactionHulls\.handler\([^()]*\)\.\w+\()view(?=[,)])",r"\1self",code)
                code=re.sub(r"(?<![\w.])view\.queue_redraw\(\)","queue_redraw()",code)
                for e in ENUMS: code=code.replace("view."+e+".",e+".")
                for c in sorted(CONSTS,key=len,reverse=True): code=code.replace("view."+c,c)
                code=re.sub(r"(?<![\w.])view\.(_[a-z]\w*)",r"\1",code)
                for f in sorted(MOVE,key=len,reverse=True):
                    code=re.sub(r"(?<![\w.])"+MOD+r"\."+f[1:]+r"\(view, ", f+"(", code)
                    code=re.sub(r"(?<![\w.])"+MOD+r"\."+f[1:]+r"\(view\)", f+"()", code)
                    code=re.sub(r"(?<![\w.])"+MOD+r"\."+f[1:]+r"\(", f+"(", code)
            out.append(code+com)
        return out
    idx=[i for i,l in enumerate(mod) if l.startswith("static func")]+[len(mod)]
    blocks={}
    for a,b in zip(idx,idx[1:]):
        nm="_"+re.match(r"static func (\w+)",mod[a]).group(1)
        e=b
        while e>a and mod[e-1].strip()=="": e-=1
        blocks[nm]=inv(mod[a:e])
    out=[];i=0
    while i<len(tv):
        if tv[i]==NOTE:
            nm=re.match(r"func (_\w+)\(",tv[i+1]).group(1)
            out.extend(blocks[nm]); i+=3; continue
        if tv[i].startswith("const %s = preload"%MOD): i+=1; continue
        out.append(tv[i]); i+=1
    open(REF,"w").write("\n".join(out))
    print("wrote %s -- now: diff <(git show HEAD:%s) %s"%(REF,TV,REF))
    sys.exit(0)

if sys.argv[1]=="scan":
    print("lines: %d"%n)
    print("\nSTATE (%d): %s"%(len(state),", ".join(state)))
    print("\nCALLS (%d): %s"%(len(calls),", ".join(calls)))
    print("\nCONSTS (%d): %s"%(len(cs),", ".join(cs)))
    print("\nENUMS: %s"%", ".join(es))
    body="\n".join(l for f in MOVE for l in src[rng[f][0]:rng[f][1]])
    print("self refs: %d"%len(re.findall(r"(?<![\w.])self(?![\w])",body)))
    for f in MOVE:
        b="\n".join(x for x in src[rng[f][0]:rng[f][1]] if not x.lstrip().startswith("#"))
        uses=set(re.findall(r"(?<![\w.])(_[a-z]\w*)",b))-{f}
        uc=[c for c in cs if re.search(r"(?<![\w.])"+c+r"(?![\w])",b)]
        pure = not (uses or uc or re.search(r"(?<![\w.])self(?![\w])",b)
                    or any(re.search(r"(?<![\w.])"+e+r"\.",b) for e in es))
        print("  %-32s %s" % (f, "PURE" if pure else ""))
    sys.exit(0)

def xform(lines,PURE):
    out=[]
    for l in lines:
        if l.lstrip().startswith("#"): out.append(l); continue
        code,com=split_comment(l)
        m=re.match(r"func (_\w+)\((.*)$",code)
        if m:
            nm,rest=m.group(1)[1:],m.group(2)
            pfx="" if m.group(1) in PURE else ("view" + ("" if rest.startswith(")") else ", "))
            code="static func %s(%s%s"%(nm,pfx,rest)
        else:
            for f in sorted(MOVE,key=len,reverse=True):
                pv = "" if f in PURE else "view"
                code=re.sub(r"(?<![\w.])"+f+r"\((\)?)",
                    lambda mm,f=f,pv=pv: "%s.%s(%s%s"%(MOD,f[1:],pv,
                        "" if mm.group(1)==")" or not pv else ", "),code)
            code=re.sub(r"(?<![\w.\"'])(_[a-z]\w*)",r"view.\1",code)
            for c in sorted(cs,key=len,reverse=True):
                code=re.sub(r"(?<![\w.])"+c+r"(?![\w])","view."+c,code)
            for e in es: code=re.sub(r"(?<![\w.])"+e+r"\.","view."+e+".",code)
            code=re.sub(r"(?<![\w.])self(?![\w])","view",code)
        out.append(code+com)
    return out

PUREF=set(json.loads(sys.argv[5])) if len(sys.argv)>5 else set()
if sys.argv[1]=="emit":
    body=[]
    for f in MOVE: body+=["",""]+xform(src[rng[f][0]:rng[f][1]],PUREF)
    open(sys.argv[4],"w").write("\n".join(body))
    # forwarders
    NOTE="# DEFINED in scripts/sim/%s.gd (RefactorPlan Phase 4)."%MOD
    fwd={}
    for f,(s,e) in ((f,rng[f]) for f in MOVE):
        sig=[]; i=s
        while True:
            sig.append(src[i])
            if src[i].rstrip().endswith(":"): break
            i+=1
        st=" ".join(x.strip() for x in sig)
        m=re.match(r"func "+f+r"\((.*)\)\s*->\s*(\S+):$",st)
        params,ret=m.group(1),m.group(2)
        args=[];d=0;cur=""
        for ch in params:
            if ch in "([{": d+=1
            if ch in ")]}": d-=1
            if ch=="," and d==0: args.append(cur); cur=""
            else: cur+=ch
        if cur.strip(): args.append(cur)
        nm=[a.split(":")[0].split("=")[0].strip() for a in args if a.strip()]
        ca=", ".join(nm)
        inner=("%s.%s(%s)"%(MOD,f[1:],ca)) if f in PUREF else \
              ("%s.%s(self%s%s)"%(MOD,f[1:],", " if ca else "",ca))
        fwd[f]=["func %s(%s) -> %s:"%(f,params,ret),"\t%s%s"%("return " if ret!="void" else "",inner)]
    out=[];i=0
    for s,e,k in sorted((rng[f][0],rng[f][1],f) for f in MOVE):
        out.extend(src[i:s]); out.append(NOTE); out.extend(fwd[k]); i=e
    out.extend(src[i:])
    open(TV,"w").write("\n".join(out))
    print("module %d lines, TacticalView -> %d"%(n,len(out)))
