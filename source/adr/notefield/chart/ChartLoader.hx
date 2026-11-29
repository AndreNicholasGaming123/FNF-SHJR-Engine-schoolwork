package adr.notefield.chart;

import adr.notefield.cache.BinCache;
import adr.notefield.cache.BinCache.CacheEntry;

class ChartLoader
{
	public static var status:String = null;
	public static var progress:Float = -1;

	public static function isChart(file:String):Bool
	{
		var lower:String = file.toLowerCase();
		if (!(StringTools.endsWith(lower, '.json') || AdrChart.isAdr(lower))) return false;
		var base:String = haxe.io.Path.withoutExtension(lower);
		return !(base == 'events' || StringTools.endsWith(base, '-events') || StringTools.endsWith(base, '-metadata') || base == 'metadata');
	}

	// Collect the main chart and compatible sidecar parts; native .adr bundles win over loose JSON.
	public static function splitFiles(main:String):Array<String>
	{
		var out:Array<String> = [main];
		var disk:String = AdrChart.diskPath(main).split('\\').join('/');
		var dir:String = haxe.io.Path.directory(disk);
		// main can be spelled differently than dir + name, so match by name or it gets loaded twice lmao
		var mainBase:String = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(disk)).toLowerCase();
		var mainPart:Int = AdrChart.partOf(main);
		var mainAdr:Bool = AdrChart.isAdr(main);
		try {
			var names:Array<String> = sys.FileSystem.readDirectory(dir);
			names.sort((a, b) -> Reflect.compare(a.toLowerCase(), b.toLowerCase()));
			var bundles:Map<String, Bool> = new Map();
			var packed:Map<String, Array<String>> = new Map();
			for (n in names) if(AdrChart.isAdr(n)) {
				bundles.set(haxe.io.Path.withoutExtension(n).toLowerCase(), true);
				// bundles hold the other split jsons too, skip those or every note counts twice
				var pn:Array<String> = AdrChart.partNames(dir + '/' + n);
				packed.set(n, pn);
				for (x in pn) if (x != '') bundles.set(x, true);
			}
			for(n in names) {
				if (!isChart(n) || StringTools.startsWith(n.toLowerCase(), 'dialogue')) continue;
				var p:String = dir + '/' + n;
				if(sys.FileSystem.isDirectory(p)) continue;
				var base:String = haxe.io.Path.withoutExtension(n).toLowerCase();
				if(!AdrChart.isAdr(n)) {
					if (!bundles.exists(base) && base != mainBase) out.push(p);
					continue;
				}
				var pn:Array<String> = packed.get(n);
				for(i in 0...AdrChart.partCount(p)) {
					if(base == mainBase && i == mainPart) continue;
					// bundles get named after the song too, its only a dupe if main is the loose json
					if(!mainAdr && base != mainBase && pn != null && i < pn.length && pn[i] == mainBase) continue;
					out.push(i == 0 ? p : p + '#' + (i + 1));
				}
			}
		} catch(e:Dynamic) {
			trace('couldnt list split charts in $dir: $e');
		}
		return out;
	}

	public static function stampOf(path:String):String
	{
		var date:Float = 0;
		var disk:String = AdrChart.diskPath(path);
		try date = sys.FileSystem.stat(disk).mtime.getTime() catch(e:Dynamic) {}
		return adr.notefield.native.Native.fileSize(disk) + ':' + date;
	}

	public static function read(path:String):JsonChart.ChartResult
	{
		var lower:String = path.toLowerCase();
		status = 'reading chart';
		progress = 0;
		var report:Float->Void = p -> progress = p;
		var r:JsonChart.ChartResult = null;
		try {
			if(AdrChart.isAdr(lower)) r = AdrChart.load(path, report);
			else r = JsonChart.load(path, report);
			if(r.meta.customTypes) throw 'custom note types require the standard Note renderer';
		} catch(e:Dynamic) {
			// Haxe has no finally clause, so reset the loader state before rethrowing.
			status = null;
			progress = -1;
			throw e;
		}
		status = null;
		progress = -1;
		return r;
	}

	static function readLayered(paths:Array<String>):JsonChart.ChartResult
	{
		var meta:ChartMeta = null;
		var builder:NoteBuilder = null;
		var parts:Array<ChartMeta.SplitPart> = [];
		var dropped:Float = 0;
		for (i in 0...paths.length) {
			var r:JsonChart.ChartResult = null;
			try {
				r = read(paths[i]);
				fourKeys(r.meta.keys, null);
			} catch(e:Dynamic) {
				// one busted chart shouldnt kill the whole song
				if (i == 0) throw e;
				trace('skipped split chart ${paths[i]}: $e');
				continue;
			}
			dropped += r.builder.dropped;
			if(r.meta.entries > 0) parts.push({speed: r.meta.speed, bpm: r.meta.bpm, startMs: r.meta.firstMs, endMs: r.meta.lastMs});
			if(builder == null) {
				meta = r.meta;
				builder = r.builder;
				continue;
			}
			for (l in 0...builder.laneCount) builder.lanes[l].takeFrom(r.builder.lanes[l]);
		}
		builder.dropped = dropped;
		builder.finish();
		meta.measure(builder);
		meta.parts = parts;
		meta.format = 'layered split (' + paths.length + ' charts)';
		return {meta: meta, builder: builder};
	}

	static function fourKeys(keys:Int, e:CacheEntry):CacheEntry
	{
		if(keys != 4) throw '$keys key chart, only 4k works for now';
		return e;
	}

	// editor chart straight from memory
	public static function fromSong(song:Dynamic, ?stash:Array<Array<Dynamic>>, ?more:NoteBuilder->Void):JsonChart.ChartResult
	{
		status = 'reading chart';
		var meta:ChartMeta = new ChartMeta();
		meta.format = 'psych 1.0 json';
		meta.song = song.song != null ? Std.string(song.song) : '';
		meta.bpm = song.bpm != null ? song.bpm : 100;
		meta.speed = song.speed != null ? song.speed : 1;
		meta.keys = 4;
		var b:NoteBuilder = new NoteBuilder(4);
		var secs:Array<Dynamic> = song.notes;
		for(i in 0...secs.length) {
			var list:Array<Dynamic> = stash != null && i < stash.length ? stash[i] : secs[i].sectionNotes;
			if(list == null) continue;
			for(n in list) {
				if(n == null) continue;
				if(Std.isOfType(n[3], String) && (n[3] : String).toLowerCase() == 'hurt note') {
					b.dropped++;
					continue;
				}
				if(n.length > 3 && n[3] != null) meta.customTypes = true;
				var lane:Int = Std.int(n[1]);
				var len:Float = n[2] != null ? n[2] : 0;
				b.add(n[0], b.laneOf(lane, lane % 8 < 4), Math.isNaN(len) ? 0 : len);
			}
		}
		if(more != null) more(b);
		b.finish();
		meta.measure(b);
		status = null;
		return {meta: meta, builder: b};
	}

	public static function stampOfAll(paths:Array<String>):String
		return paths.length == 1 ? stampOf(paths[0]) : [for (p in paths) haxe.io.Path.withoutDirectory(p) + '=' + stampOf(p)].join('|');

	public static function entryFor(cache:BinCache, key:String, paths:Array<String>, threads:Int):CacheEntry
	{
		var stamp:String = stampOfAll(paths);
		var hit:CacheEntry = cache.find(key, stamp);
		if (hit != null) return fourKeys(hit.keys, hit);
		var r = paths.length == 1 ? read(paths[0]) : readLayered(paths);
		fourKeys(r.meta.keys, null);
		status = 'making cache';
		var e:CacheEntry = cache.store(key, stamp, r.meta, r.builder, threads);
		status = null;
		return e;
	}
}
