# Ray tracing in a weekend, ported from raytracing-c (itself from raytracing-nim,
# branch optimized) to Roc 0.1.0, on the basic-cli platform. Renders the random
# sphere scene to ray.tga.
#
#   roc build main.roc
#   ./main [samples] [--threads n]
#
# The math, the random numbers and the scene are those of raytracing-c, operation
# by operation and all in F32. Roc 0.1.0 has no threads, so it renders on one
# (--threads is accepted and ignored), and it computes the image rows bottom up,
# straight into the TGA's byte order. The hit test is one pass over a list of
# sphere records, with the same arithmetic as C's two passes.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst" }

import pf.OsStr
import pf.Stdout
import pf.Path

V3 : { x : F32, y : F32, z : F32 }
Ray : { a : V3, b : V3 }
Kind : [Lambertian, Metalic, Dielectric]
Sphere : { ox : F32, oy : F32, oz : F32, rr : F32, rad : F32, kind : Kind, albedo : V3, param : F32 }
Cam : { origin : V3, corner : V3, hor : V3, vert : V3, cu : V3, cv : V3, lens : F32 }

width : U32
width = 1200

height : U32
height = 600

far : F32
far = 1000000000.0

t_min : F32
t_min = 0.01

# Vec
# ---

vec : F32, F32, F32 -> V3
vec = |x, y, z| { x: x, y: y, z: z }

add : V3, V3 -> V3
add = |a, b| vec(a.x + b.x, a.y + b.y, a.z + b.z)

sub : V3, V3 -> V3
sub = |a, b| vec(a.x - b.x, a.y - b.y, a.z - b.z)

mul : V3, V3 -> V3
mul = |a, b| vec(a.x * b.x, a.y * b.y, a.z * b.z)

scale : V3, F32 -> V3
scale = |v, k| vec(v.x * k, v.y * k, v.z * k)

divk : V3, F32 -> V3
divk = |v, k| vec(v.x / k, v.y / k, v.z / k)

neg : V3 -> V3
neg = |v| vec(0.0 - v.x, 0.0 - v.y, 0.0 - v.z)

dot : V3, V3 -> F32
dot = |a, b| a.x * b.x + a.y * b.y + a.z * b.z

cross : V3, V3 -> V3
cross = |a, b| vec(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)

len : V3 -> F32
len = |v| F32.sqrt(dot(v, v))

# not a plain normalize: the + 0.0001 is the Nim original's
unit_of : V3 -> V3
unit_of = |v| scale(v, 1.0 / (len(v) + 0.0001))

reflect : V3, V3 -> V3
reflect = |v, n| sub(v, scale(n, dot(v, n) * 2.0))

zero : V3
zero = { x: 0.0, y: 0.0, z: 0.0 }

one : V3
one = { x: 1.0, y: 1.0, z: 1.0 }

# Random
# ------
# A xorshift32 state; each pixel seeds its own from its index. A state is fresh
# until read: unif reads it, step steps past it.

rng_hash : U32 -> U32
rng_hash = |x| {
	a = x.bitwise_xor(x.shr_zf_wrap(16)).times_wrap(2146121005)
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2221713035)
	b.bitwise_xor(b.shr_zf_wrap(16))
}

step : U32 -> U32
step = |s0| {
	s1 = s0.bitwise_xor(s0.shl_wrap(13))
	s2 = s1.bitwise_xor(s1.shr_zf_wrap(17))
	s2.bitwise_xor(s2.shl_wrap(5))
}

step2 : U32 -> U32
step2 = |s| step(step(s))

step3 : U32 -> U32
step3 = |s| step(step(step(s)))

# rand(1f): the float in [0, 1) of a state
unif : U32 -> F32
unif = |s| s.shr_zf_wrap(8).to_f32() / 16777216.0

at : U32, U32 -> F32
at = |h, j| unif(rng_hash(h.plus_wrap(j)))

# the point in [-1, 1]^3 drawn from s, step(s) and step2(s)
vec3_of : U32 -> V3
vec3_of = |s| {
	s1 = step(s)
	vec(2.0 * unif(s) - 1.0, 2.0 * unif(s1) - 1.0, 2.0 * unif(step(s1)) - 1.0)
}

vec2_of : U32 -> V3
vec2_of = |s| vec(2.0 * unif(s) - 1.0, 2.0 * unif(step(s)) - 1.0, 0.0)

# randInSphere and randInDisk: the state whose point is accepted (outside the
# unit ball, as in the old v3.nim), giving up after 64 redraws.
in_sphere : U32 -> U32
in_sphere = |s0| {
	var $s = s0
	var $k = 0.U32
	while $k < 64 {
		p = vec3_of($s)
		if dot(p, p) >= 1.0 {
			return $s
		}
		$s = step3($s)
		$k = $k + 1
	}
	$s
}

in_disk : U32 -> U32
in_disk = |s0| {
	var $s = s0
	var $k = 0.U32
	while $k < 64 {
		p = vec2_of($s)
		if dot(p, p) >= 1.0 {
			return $s
		}
		$s = step2($s)
		$k = $k + 1
	}
	$s
}

# Camera
# ------

new_cam : V3, V3 -> Cam
new_cam = |from, to| {
	vup = vec(0.0, 1.0, 0.0)
	dist = sub(from, to)
	w = unit_of(dist)
	uu = unit_of(cross(vup, w))
	v = cross(w, uu)
	fd = len(dist)
	pi : F32
	pi = 3.14159265
	hh = F32.tan(20.0 * pi / 180.0 / 2.0)
	hw = 2.0 * hh
	# v points up; rows go top to bottom, so the corner is the top left and the
	# vertical span points down
	corner = sub(add(sub(from, scale(uu, hw * fd)), scale(v, hh * fd)), scale(w, fd))
	lens : F32
	lens = 0.005
	{
		origin: from,
		corner: corner,
		hor: scale(uu, hw * fd * 2.0),
		vert: scale(v, 0.0 - hh * fd * 2.0),
		cu: uu,
		cv: v,
		lens: lens / 2.0,
	}
}

# d: the randInDisk() point for the lens
cam_ray : Cam, F32, F32, V3 -> Ray
cam_ray = |c, pu, pv, d| {
	offset = add(scale(c.cu, d.x * c.lens), scale(c.cv, d.y * c.lens))
	uh = scale(c.hor, pu)
	vv = sub(sub(scale(c.vert, pv), c.origin), offset)
	{ a: sub(c.origin, offset), b: add(c.corner, add(uh, vv)) }
}

# Scene
# -----

sphere : V3, F32, Kind, V3, F32 -> Sphere
sphere = |o, r, kind, albedo, param| {
	ox: o.x,
	oy: o.y,
	oz: o.z,
	rr: r * r,
	rad: r,
	kind: kind,
	albedo: albedo,
	param: param,
}

# a cell's sphere from its random numbers h + 3, h + 4, ..
cell : V3, F32, U32 -> Sphere
cell = |c, mp, h| {
	if mp < 0.8 {
		sphere(c, 0.2, Lambertian, vec(at(h, 3) * at(h, 4), at(h, 5) * at(h, 6), at(h, 7) * at(h, 8)), 0.0)
	} else if mp < 0.95 {
		sphere(c, 0.2, Metalic, vec(0.5 * (at(h, 3) + 1.0), 0.5 * (at(h, 4) + 1.0), 0.5 * (at(h, 5) + 1.0)), 0.01)
	} else {
		sphere(c, 0.2, Dielectric, zero, 1.5)
	}
}

# The ground, the kept cells from the last to the first, then the three big
# spheres: the order of the Bend scene, so a tie between two spheres goes the
# same way.
build_scene : {} -> List(Sphere)
build_scene = |_| {
	var $spheres = [sphere(vec(0.0, -1000.0, 0.0), 1000.0, Lambertian, vec(0.5, 0.5, 0.5), 0.0)]
	tilt : F32
	tilt = 0.2
	var $k = 484.U32
	while $k > 0 {
		$k = $k - 1
		# the 22 x 22 grid, cell k at (k / 22 - 11, k % 22 - 11)
		h = $k * 16 + 1000
		mp = at(h, 0)
		cx = $k.div_trunc_by(22).to_f32() - 11.0 + 0.9 + at(h, 1)
		cz = $k.rem_by(22).to_f32() - 11.0 + 0.9 + at(h, 2)
		c = vec(cx, 0.2, cz)
		if len(sub(c, vec(4.0, 0.2, 0.0))) > 0.9 {
			cy = 0.2 - tilt / 45.0 * len(c)
			$spheres = $spheres.append(cell(vec(cx, cy, cz), mp, h))
		}
	}
	$spheres = $spheres.append(sphere(vec(0.0, 1.0, 0.0), 1.0, Dielectric, zero, 1.5))
	$spheres = $spheres.append(sphere(vec(-4.0, 1.0, 0.0), 1.0, Lambertian, vec(0.4, 0.2, 0.1), 0.0))
	$spheres = $spheres.append(sphere(vec(4.0, 1.0, 0.0), 1.0, Metalic, vec(0.7, 0.6, 0.5), 0.01))
	$spheres
}

# Hits
# ----

# The nearest sphere in (0.01, far): found, its index and t. The same
# arithmetic per sphere as raytracing-c's two passes.
hit : List(Sphere), Ray -> { found : Bool, i : U64, t : F32 }
hit = |spheres, r| {
	a = r.a
	b = r.b
	qa = dot(b, b)
	var $closest = far
	var $best = 0.U64
	var $found = False
	var $i = 0.U64
	for s in spheres {
		cx = a.x - s.ox
		cy = a.y - s.oy
		cz = a.z - s.oz
		qb = cx * b.x + cy * b.y + cz * b.z
		qc = cx * cx + cy * cy + cz * cz - s.rr
		disc = qb * qb - qa * qc
		if disc > 0.0 {
			sq = F32.sqrt(disc)
			tm = (0.0 - qb - sq) / qa
			if tm > t_min and tm < $closest {
				$closest = tm
				$best = $i
				$found = True
			} else {
				tp = (0.0 - qb + sq) / qa
				if tp > t_min and tp < $closest {
					$closest = tp
					$best = $i
					$found = True
				}
			}
		}
		$i = $i + 1
	}
	{ found: $found, i: $best, t: $closest }
}

# Color
# -----

sky : V3 -> V3
sky = |d| {
	t = 0.5 * (unit_of(d).y + 1.0)
	add(scale(one, 1.0 - t), scale(vec(0.5, 0.7, 1.0), t))
}

schlick : F32, F32 -> F32
schlick = |cosine, ri| {
	r0 = (1.0 - ri) / (1.0 + ri)
	r = r0 * r0
	r + (1.0 - r) * pow5(1.0 - cosine)
}

# x^5 as C's powf(x, 5.0f) gives it. glibc's powf works in double and rounds
# once, so it is almost always the correctly rounded result. Roc's F32.pow is
# fdlibm's binary32 powf, which is off by one bit for some inputs, and that flips
# a few reflect-or-refract choices in the glass (742 of 720,000 pixels at 1 spp).
# Raising in F64 and rounding once gives glibc's value.
pow5 : F32 -> F32
pow5 = |x| F64.pow(x.to_f64(), 5.0).to_f32_wrap()

# What a bounce leaves: the next ray, the color so far, the generator state,
# and whether the ray died (a metal reflection into the surface: black).
Bounce : { ray : Ray, acc : V3, s : U32, dead : Bool }

scatter : Sphere, Ray, F32, V3, U32 -> Bounce
scatter = |sp, ray, t, acc, s| {
	b = ray.b
	p = add(ray.a, scale(b, t))
	nrm = divk(sub(p, vec(sp.ox, sp.oy, sp.oz)), sp.rad)
	match sp.kind {
		Lambertian => {
			c = in_sphere(s)
			target = add(add(p, nrm), vec3_of(c))
			{ ray: { a: p, b: sub(target, p) }, acc: mul(acc, sp.albedo), s: step3(c), dead: False }
		}
		Metalic => {
			c = in_sphere(s)
			d = add(reflect(unit_of(b), nrm), scale(vec3_of(c), sp.param))
			{ ray: { a: p, b: d }, acc: mul(acc, sp.albedo), s: step3(c), dead: dot(d, nrm) <= 0.0 }
		}
		Dielectric => {
			refraction = sp.param
			bn = dot(b, nrm)
			inside = bn > 0.0
			out = if (inside) neg(nrm) else nrm
			ni = if (inside) refraction else 1.0 / refraction
			cos0 = 0.0 - bn / len(b)
			cosine = if (inside) 0.0 - cos0 * refraction else cos0
			nv = unit_of(b)
			dt = dot(nv, out)
			disc = 1.0 - ni * ni * (1.0 - dt * dt)
			through = disc > 0.0 and unif(s) > schlick(cosine, refraction)
			d = if (through) sub(scale(sub(nv, scale(out, dt)), ni), scale(out, F32.sqrt(disc))) else reflect(b, nrm)
			{ ray: { a: p, b: d }, acc: acc, s: step(s), dead: False }
		}
	}
}

# Up to 49 bounces, then a last hit test, whose hit is black. Returns the color
# and the generator state, advanced.
color : List(Sphere), Ray, U32 -> { col : V3, s : U32 }
color = |spheres, ray0, s0| {
	var $ray = ray0
	var $acc = one
	var $s = s0
	var $bounce = 0.U32
	while $bounce < 49 {
		h = hit(spheres, $ray)
		if !h.found {
			return { col: mul($acc, sky($ray.b)), s: $s }
		}
		sp = match spheres.get(h.i) {
			Ok(found) => found
			Err(_) => crash "no such sphere"
		}
		next = scatter(sp, $ray, h.t, $acc, $s)
		if next.dead {
			return { col: zero, s: next.s }
		}
		$ray = next.ray
		$acc = next.acc
		$s = next.s
		$bounce = $bounce + 1
	}
	last = hit(spheres, $ray)
	{ col: if (last.found) zero else mul($acc, sky($ray.b)), s: $s }
}

to_byte : F32 -> U8
to_byte = |x| (255.99 * F32.sqrt(x)).to_u32_wrap().bitwise_and(255).to_u8_wrap()

# Render
# ------

# One pixel: ns samples averaged.
pixel : List(Sphere), Cam, U32, U32, U32 -> { r : U8, g : U8, b : U8 }
pixel = |spheres, cam, ns, x, y| {
	var $s = rng_hash(y * width + x + 1)
	var $sum = zero
	var $k = 0.U32
	while $k < ns {
		d = in_disk(step2($s))
		r = cam_ray(cam, (x.to_f32() + unif($s)) / width.to_f32(), (y.to_f32() + unif(step($s))) / height.to_f32(), vec2_of(d))
		res = color(spheres, r, step2(d))
		$sum = add($sum, res.col)
		$s = res.s
		$k = $k + 1
	}
	m = divk($sum, ns.to_f32())
	{ r: to_byte(m.x), g: to_byte(m.y), b: to_byte(m.z) }
}

# The TGA file: its header, then the rows bottom up as b, g, r.
render : List(Sphere), Cam, U32 -> List(U8)
render = |spheres, cam, ns| {
	header : List(U8)
	header = [0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 176, 4, 88, 2, 24, 0]
	var $out = List.with_capacity(18 + 1200 * 600 * 3).concat(header)
	var $y = height
	while $y > 0 {
		$y = $y - 1
		var $x = 0.U32
		while $x < width {
			px = pixel(spheres, cam, ns, $x, $y)
			$out = $out.append(px.b).append(px.g).append(px.r)
			$x = $x + 1
		}
	}
	$out
}

# The samples per pixel: the first argument that is a positive number, skipping
# the value of --threads.
samples : List(OsStr) -> U32
samples = |args| {
	var $ns = 64.U32
	var $skip = False
	for arg in args {
		text = OsStr.to_str_try(arg).ok_or("")
		if $skip {
			$skip = False
		} else if text == "--threads" {
			$skip = True
		} else {
			k = U32.from_str(text).ok_or(0)
			if k > 0 {
				$ns = k
			}
		}
	}
	$ns
}

# Debugging: the path of one pixel's first sample as bit patterns, the same lines
# as tools/trace.c prints for raytracing-c, and the bits of the F32 constants.
fb : F32 -> Str
fb = |f| f.to_bits().to_str()

vb : Str, V3 -> Str
vb = |name, v| " ${name}=${fb(v.x)},${fb(v.y)},${fb(v.z)}"

constants : {} -> Str
constants = |_| {
	pi : F32
	pi = 3.14159265
	lens : F32
	lens = 0.005
	tilt : F32
	tilt = 0.2
	a : F32
	a = 0.0001
	b : F32
	b = 255.99
	c : F32
	c = 0.95
	d : F32
	d = 0.8
	e : F32
	e = 0.9
	f : F32
	f = 0.01
	g : F32
	g = 1.5
	h : F32
	h = 0.4
	i : F32
	i = 0.7
	j : F32
	j = 0.6
	"constants pi=${fb(pi)} lens=${fb(lens)} tilt=${fb(tilt)} 0.0001=${fb(a)} 255.99=${fb(b)} 0.95=${fb(c)} 0.8=${fb(d)} 0.9=${fb(e)} 0.01=${fb(f)} 1.5=${fb(g)} 0.4=${fb(h)} 0.7=${fb(i)} 0.6=${fb(j)} t_min=${fb(t_min)} angle=${fb(20.0 * pi / 180.0 / 2.0)} tan=${fb(F32.tan(20.0 * pi / 180.0 / 2.0))}"
}

trace : List(Sphere), Cam, U32, U32 -> Str
trace = |spheres, cam, x, y| {
	var $lines = [constants({}), "spheres ${spheres.len().to_str()}${vb("corner", cam.corner)}${vb("hor", cam.hor)}${vb("vert", cam.vert)}"]
	s0 = rng_hash(y * width + x + 1)
	d = in_disk(step2(s0))
	var $ray = cam_ray(cam, (x.to_f32() + unif(s0)) / width.to_f32(), (y.to_f32() + unif(step(s0))) / height.to_f32(), vec2_of(d))
	var $s = step2(d)
	var $acc = one
	var $bounce = 0.U32
	while $bounce < 49 {
		h = hit(spheres, $ray)
		hit_str = if (h.found) h.i.to_str() else "-1"
		$lines = $lines.append("bounce ${$bounce.to_str()} s=${$s.to_str()}${vb("a", $ray.a)}${vb("b", $ray.b)} hit=${hit_str} t=${fb(h.t)}")
		if !h.found {
			return Str.join_with($lines, "\n")
		}
		sp = match spheres.get(h.i) {
			Ok(found) => found
			Err(_) => crash "no such sphere"
		}
		if sp.kind == Dielectric {
			b = $ray.b
			p = add($ray.a, scale(b, h.t))
			nrm = divk(sub(p, vec(sp.ox, sp.oy, sp.oz)), sp.rad)
			bn = dot(b, nrm)
			inside = bn > 0.0
			out = if (inside) neg(nrm) else nrm
			ni = if (inside) sp.param else 1.0 / sp.param
			cos0 = 0.0 - bn / len(b)
			cosine = if (inside) 0.0 - cos0 * sp.param else cos0
			nv = unit_of(b)
			dt = dot(nv, out)
			disc = 1.0 - ni * ni * (1.0 - dt * dt)
			sch = schlick(cosine, sp.param)
			through = if (disc > 0.0 and unif($s) > sch) "1" else "0"
			$lines = $lines.append("  glass cosine=${fb(cosine)} schlick=${fb(sch)} u=${fb(unif($s))} disc=${fb(disc)} through=${through}")
		}
		next = scatter(sp, $ray, h.t, $acc, $s)
		if next.dead {
			$lines = $lines.append("dead")
			return Str.join_with($lines, "\n")
		}
		$ray = next.ray
		$acc = next.acc
		$s = next.s
		$bounce = $bounce + 1
	}
	Str.join_with($lines, "\n")
}

main! : List(OsStr) => Try({}, _)
main! = |args| {
	texts = args.map(|arg| OsStr.to_str_try(arg).ok_or(""))
	match texts {
		["trace", xs, ys] => {
			x = U32.from_str(xs).ok_or(0)
			y = U32.from_str(ys).ok_or(0)
			Stdout.line!(trace(build_scene({}), new_cam(vec(-1.0, 1.0, 18.0), vec(0.0, 1.0, -1.0)), x, y))?
			return Ok({})
		}
		_ => {}
	}
	ns = samples(args)
	Stdout.line!("rendering 1200x600 at ${ns.to_str()} samples per pixel")?
	spheres = build_scene({})
	cam = new_cam(vec(-1.0, 1.0, 18.0), vec(0.0, 1.0, -1.0))
	tga = render(spheres, cam, ns)
	file : Path
	file = "ray.tga"
	file.write_bytes!(tga)?
	Stdout.line!("wrote ray.tga")?
	Ok({})
}
