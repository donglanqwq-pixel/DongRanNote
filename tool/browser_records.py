"""Read a consistent logical record view for browser regression assertions."""

# Decode only after the readonly transaction completes: every referenced block
# then belongs to the same IndexedDB snapshot as the physical catalog.
READ_DB = r"""() => new Promise((resolve, reject) => {
 const prefix = '__dn_page_blocks_v1/';
 const request = indexedDB.open('lightweight_notes_v1');
 request.onupgradeneeded = () => request.transaction.abort();
 request.onerror = () => reject(new Error(`Cannot read notes: ${request.error}`));
 request.onsuccess = () => {
  const db = request.result, records = new Map();
  let tx;
  try { tx = db.transaction('records', 'readonly'); }
  catch (error) { db.close(); reject(error); return; }
  const cursor = tx.objectStore('records').openCursor();
  cursor.onsuccess = () => {
   const item = cursor.result;
   if (!item) return;
   const key = String(item.key);
   if (key === 'catalog' || key.startsWith('notebook/') || key.startsWith('page/') ||
       ['page/', 'object/', 'points/'].some(kind => key.startsWith(prefix + kind))) {
    records.set(key, new Uint8Array(item.value));
   }
   item.continue();
  };
  tx.onabort = tx.onerror = () => { db.close(); reject(new Error(`Cannot read notes: ${tx.error}`)); };
  tx.oncomplete = () => {
   db.close();
   try {
    const fail = message => { throw new Error(`Invalid note records: ${message}`); };
    const map = (value, label) => {
     if (!value || typeof value !== 'object' || Array.isArray(value)) fail(label);
     return value;
    };
    const list = (value, label) => {
     if (!Array.isArray(value)) fail(label);
     return value;
    };
    const fields = (value, names, label) => {
     map(value, label);
     if (Object.keys(value).length !== names.length ||
         !names.every(name => Object.hasOwn(value, name))) fail(label);
    };
    const load = key => {
     if (!records.has(key)) fail(`missing reference ${key}`);
     return records.get(key);
    };
    const json = bytes => map(JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(bytes)), 'JSON object');
    const ref = (value, kind) => {
     if (typeof value !== 'string' ||
         !new RegExp('^' + prefix + kind + '/[0-9a-f]{64}$').test(value)) fail(`${kind} reference`);
     return value;
    };
    const decodePage = (key, reference) => {
     if (!/^page\/[^/]+\/[^/]+$/.test(key)) fail('logical page key');
     const bytes = load(ref(reference, 'page'));
     if (bytes.length < 5 || ![68, 78, 80, 66].every((b, i) => bytes[i] === b)) fail('page manifest magic');
     if (bytes[4] !== 1) fail(`unsupported page manifest version ${bytes[4]}`);
     const root = json(bytes.subarray(5));
     fields(root, ['page', 'objects'], 'page manifest fields');
     const page = map(root.page, 'page metadata');
     if (Object.hasOwn(page, 'objects') || page.id !== key.split('/')[2]) fail('page metadata');
     const ids = new Set();
     const objects = list(root.objects, 'object references').map(reference => {
      const record = json(load(ref(reference, 'object')));
      fields(record, ['object', 'points', 'pointCount'], 'object record fields');
      const object = map(record.object, 'object metadata');
      if (typeof object.id !== 'string' || !object.id || ids.has(object.id) ||
          Object.hasOwn(object, 'points')) fail('object metadata');
      ids.add(object.id);
      if (!Number.isSafeInteger(record.pointCount) || record.pointCount < 0) fail('pointCount');
      const points = [];
      for (const group of list(record.points, 'point groups')) {
       if (list(group, 'point columns').length !== 6) fail('point group requires six columns');
       const columns = group.map(reference => load(ref(reference, 'points')));
       const length = columns[0].length;
       if (length < 8 || length > 512 * 8 || length % 8 ||
           columns.some(column => column.length !== length)) fail('point column length');
       if (points.length + length / 8 > record.pointCount) fail('point total exceeds pointCount');
       const views = columns.map(column => new DataView(column.buffer, column.byteOffset, column.byteLength));
       for (let offset = 0; offset < length; offset += 8) {
        const point = views.map(view => view.getFloat64(offset, true));
        if (!point.every(Number.isFinite)) fail('nonfinite point');
        points.push(point);
       }
      }
      if (points.length !== record.pointCount) fail('point total differs from pointCount');
      return {...object, points};
     });
     return {...page, objects};
    };
    const result = {};
    for (const [key, bytes] of records) {
     if (key.startsWith('notebook/') || key.startsWith('page/')) result[key] = json(bytes);
    }
    if (!records.has('catalog') && Object.keys(result).length) fail('missing catalog');
    if (records.has('catalog')) {
     const catalog = json(load('catalog'));
     if (catalog.version === 1) result.catalog = catalog;
     else {
      if (catalog.version !== 3001 || catalog.format !== 'dongran-page-blocks-v1') fail('unsupported catalog version or format');
      const logical = map(catalog.catalog, 'logical catalog');
      if (logical.version !== 1) fail('unsupported logical catalog version');
      result.catalog = logical;
      for (const [key, reference] of Object.entries(map(catalog.pages, 'page roots'))) {
       result[key] = decodePage(key, reference);
      }
     }
    }
    resolve(result);
   } catch (error) { reject(error); }
  };
 };
})"""
