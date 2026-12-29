// The calls the TypeScript SDK gives a developer, for surface_check.ts,
// read by the TypeScript compiler from packages/ts/src/index.ts, the one
// file the package exports. In three passes:
//
// 1. The declarations. Every type and value the index exports, and every
//    type of the SDK's reachable from one (a parameter, a result, a
//    member): each method of theirs is a call, in the object `objects`
//    names its type by. A type with a method and no entry there is
//    reported under its own name, so it cannot be passed over.
// 2. The functions behind them. The compiler lets a function with fewer
//    parameters, other names, a default or a rest parameter stand where
//    a type asks for one, so each function given as one of these methods
//    is read too, and held to its declaration: `...given` behind
//    `(id, data)` is refused. A method with no function found is
//    refused, so a change this cannot follow is said, never assumed.
//    With that, the compiler's own errors in packages/ts/src: a function
//    whose types do not agree is one.
// 3. The objects themselves, made as the SDK makes them: a method that
//    is not declared (put there with a cast), and one that counts other
//    parameters than its declaration. What the SDK makes only while it
//    runs a CALL (a handle's and a worker's `db`) is not made here: the
//    second pass reads its functions.
//
// It cannot see what a call does with what it is given, or a function
// that reads `arguments`.

import { existsSync } from "node:fs";
import { join, relative } from "node:path";
import { pathToFileURL } from "node:url";
import ts from "typescript";
import type { Argument, Call, Surface } from "./surface_check.js";

/** The list's name of each type a developer is given an object of. */
const objects: Record<string, string> = {
  Page: "page", PrefetchDb: "prefetch_db", WriteDb: "write_db", WriteRows: "write_rows",
  ReadDb: "worker_db", Workers: "worker", Actions: "action", Random: "random",
  Pack: "pack",
};
/** The two that are imported as values, and the type each must have. */
const values: Record<string, string> = { worker: "Workers", action: "Actions" };

function snake(name: string): string {
  return name.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase();
}

function argumentsOf(parameters: readonly ts.ParameterDeclaration[]): Argument[] {
  return parameters
    .filter((parameter) => parameter.name.getText() !== "this")
    .map((parameter) => ({
      name: snake(parameter.name.getText()),
      loose: parameter.dotDotDotToken !== undefined ? "any number"
        : parameter.initializer !== undefined ? "with a default"
        : parameter.questionToken !== undefined ? "optional" : null,
    }));
}

/** Files read in place of the disk's, by absolute path: for the test,
 *  which plants what must be refused. */
export type Overlay = ReadonlyMap<string, string>;

class Reader {
  readonly checker: ts.TypeChecker;
  readonly surface: Surface = { calls: [], options: { packed: null, place: null, shown: null }, refused: [] };
  /** Each method's declaration, and the call it is. */
  readonly declared = new Map<ts.Node, Call>();
  private readonly seen = new Set<ts.Type>();

  constructor(readonly root: string, readonly source: string, readonly program: ts.Program) {
    this.checker = program.getTypeChecker();
  }

  at(node: ts.Node): string {
    const file = node.getSourceFile();
    const { line } = file.getLineAndCharacterOfPosition(node.getStart());
    return `${relative(this.root, file.fileName)}:${line + 1}`;
  }

  private own(node: ts.Node | undefined): node is ts.Node {
    return node !== undefined && node.getSourceFile().fileName.startsWith(this.source);
  }

  /** One method: each way it is declared to be called. */
  private method(object: string, method: string, signatures: readonly ts.Signature[]): void {
    if (signatures.length > 1) {
      this.surface.refused.push(
        `${object}.${method} is declared ${signatures.length} ways ` +
        `(${this.at(signatures[0].declaration!)}); a call has one shape`);
    }
    for (const signature of signatures) {
      const declaration = signature.declaration as ts.SignatureDeclaration;
      const call: Call = {
        object, method: method.startsWith("<") ? method : snake(method),
        arguments: argumentsOf(declaration.parameters as ts.NodeArray<ts.ParameterDeclaration>),
        at: this.at(declaration),
      };
      this.surface.calls.push(call);
      this.declared.set(declaration, call);
      for (const parameter of signature.getParameters()) {
        const type = this.checker.getTypeOfSymbolAtLocation(parameter, declaration);
        const name = snake(parameter.name);
        if (name in this.surface.options) this.surface.options[name] = this.words(type);
        this.type(type);
      }
      this.type(signature.getReturnType());
    }
  }

  /** The keys of an argument that is options: `{ append: ... } | ...`. */
  private words(type: ts.Type): string[] {
    const members = type.isUnion() ? type.types : [type];
    return [...new Set(members.flatMap((each) => each.getProperties().map((key) => key.name)))];
  }

  /** Every method of a type of the SDK's, and of those it leads to. */
  type(type: ts.Type): void {
    if (this.seen.has(type)) return;
    this.seen.add(type);
    if (type.isUnionOrIntersection()) return type.types.forEach((each) => this.type(each));
    for (const each of type.aliasTypeArguments ?? []) this.type(each);
    if (this.checker.isArrayType(type) || (type as ts.TypeReference).target !== undefined) {
      this.checker.getTypeArguments(type as ts.TypeReference).forEach((each) => this.type(each));
    }
    const symbol = type.aliasSymbol ?? type.getSymbol();
    const place = symbol?.declarations?.[0];
    if (!this.own(place)) return;
    const object = objects[symbol!.name] ?? snake(symbol!.name);
    const named = this.checker.getIndexInfoOfType(type, ts.IndexKind.String);
    if (named !== undefined) {
      const signatures = named.type.getCallSignatures();
      if (signatures.length > 0) this.method(object, "<name>", signatures);
      else this.type(named.type);
    }
    for (const property of type.getProperties()) {
      const declaration = property.declarations?.[0];
      if (!this.own(declaration)) continue;
      const of = this.checker.getTypeOfSymbolAtLocation(property, declaration);
      const signatures = this.checker.getNonNullableType(of).getCallSignatures();
      if (signatures.length === 0) this.type(of);
      else this.method(object, property.name, signatures);
      const optional = (property.flags & ts.SymbolFlags.Optional) !== 0;
      if (optional && signatures.length > 0) {
        this.surface.refused.push(
          `${object}.${property.name} may be left out of its object (${this.at(declaration)}); ` +
          `a call is always there`);
      }
    }
  }

  /** What the index exports. */
  exports(index: ts.SourceFile): void {
    const given = new Set<string>();
    for (const exported of this.checker.getExportsOfModule(
      this.checker.getSymbolAtLocation(index)!)) {
      const symbol = (exported.flags & ts.SymbolFlags.Alias) !== 0
        ? this.checker.getAliasedSymbol(exported) : exported;
      if ((symbol.flags & ts.SymbolFlags.Type) !== 0) {
        this.type(this.checker.getDeclaredTypeOfSymbol(symbol));
      }
      if ((symbol.flags & ts.SymbolFlags.Value) === 0) continue;
      const type = this.checker.getTypeOfSymbolAtLocation(symbol, index);
      const signatures = type.getCallSignatures();
      if (signatures.length > 0) {
        this.method("functions", exported.name, signatures);
        // The calls it holds beside being one: `pack.delete`.
        this.type(type);
        // A function declared with its body is its own implementation.
        continue;
      }
      given.add(exported.name);
      const alias = type.aliasSymbol?.name ?? type.getSymbol()?.name;
      if (alias !== values[exported.name]) {
        this.surface.refused.push(
          `the export ${exported.name} is ${this.checker.typeToString(type)}, and ` +
          `src/scripts/surface_ts.ts knows no object of that name and type (\`values\`)`);
      }
      this.type(type);
    }
    for (const name of Object.keys(values)) {
      if (!given.has(name)) this.surface.refused.push(`the package does not export ${name}`);
    }
  }

  /** The calls whose method `type` is: none, one, or each of a union
   *  (`PrefetchDb["query" | "queryAll"]`, one function for both). */
  private callsOf(type: ts.Type | undefined): Call[] {
    if (type === undefined) return [];
    const members = type.isUnion() ? type.types : [type];
    return members.flatMap((each) => each.getCallSignatures()).flatMap(({ declaration }) =>
      (declaration && this.declared.get(declaration)) ?? []);
  }

  /** Every function given where one of the methods is asked for, held to
   *  the declaration. */
  implementations(): void {
    const met = new Set<Call>();
    for (const file of this.program.getSourceFiles()) {
      if (!file.fileName.startsWith(this.source) || file.isDeclarationFile) continue;
      const visit = (node: ts.Node): void => {
        this.implementation(node, met);
        ts.forEachChild(node, visit);
      };
      visit(file);
    }
    for (const [declaration, call] of this.declared) {
      if (met.has(call) || (declaration as ts.FunctionDeclaration).body !== undefined) continue;
      this.surface.refused.push(
        `${call.object}.${call.method}: no function of packages/ts/src was found to be it ` +
        `(${call.at}), so what it takes was not checked`);
    }
  }

  private implementation(node: ts.Node, met: Set<Call>): void {
    if (ts.isClassDeclaration(node)) return this.classed(node, met);
    if (ts.isMethodDeclaration(node) && ts.isObjectLiteralExpression(node.parent)) {
      const type = this.checker.getContextualType(node.parent);
      const property = type?.getProperty(node.name.getText());
      if (property === undefined) return;
      this.hold(this.checker.getTypeOfSymbolAtLocation(property, node), node, met);
      return;
    }
    if (ts.isFunctionExpression(node) || ts.isArrowFunction(node)) {
      this.hold(this.checker.getContextualType(node), node, met);
      return;
    }
    // A function declared apart, given by its name: `{ execute: dbExecute }`,
    // or put together with others into one that has methods.
    if (!ts.isIdentifier(node) || !ts.isExpression(node)) return;
    if (ts.isPropertyAccessExpression(node.parent)) return;
    const symbol = this.checker.getSymbolAtLocation(node);
    const declaration = symbol?.valueDeclaration;
    if (declaration === undefined || !ts.isFunctionDeclaration(declaration)) return;
    if (declaration.name === node) return;
    this.hold(this.assembled(node) ?? this.checker.getContextualType(node), declaration, met);
  }

  /** What `node` is asked to be where a function and its methods are put
   *  together, which the compiler gives no type of its own:
   *  `const pack: Pack = Object.freeze(Object.assign(packBytes, { delete: packDelete }))`. */
  private assembled(node: ts.Expression): ts.Type | undefined {
    let whole: ts.Node = node;
    let method: string | null = null;
    if (ts.isPropertyAssignment(node.parent)) {
      method = node.parent.name.getText();
      whole = node.parent.parent;
    }
    const within = whole;
    while (ts.isCallExpression(whole.parent) &&
      /^Object\.(assign|freeze)$/.test(whole.parent.expression.getText())) whole = whole.parent;
    if (whole === within) return undefined;
    const variable = whole.parent;
    if (!ts.isVariableDeclaration(variable) || variable.type === undefined) return undefined;
    const type = this.checker.getTypeFromTypeNode(variable.type);
    if (method === null) return type;
    const property = type.getProperty(method);
    return property && this.checker.getTypeOfSymbolAtLocation(property, node);
  }

  /** A class that says it is one: `class HandlerRandom implements Random`. */
  private classed(node: ts.ClassDeclaration, met: Set<Call>): void {
    for (const clause of node.heritageClauses ?? []) {
      if (clause.token !== ts.SyntaxKind.ImplementsKeyword) continue;
      for (const property of clause.types.flatMap((each) =>
        this.checker.getTypeAtLocation(each).getProperties())) {
        const member = node.members.find((each) => each.name?.getText() === property.name);
        if (member === undefined || !ts.isMethodDeclaration(member)) continue;
        this.hold(this.checker.getTypeOfSymbolAtLocation(property, node), member, met);
      }
    }
  }

  /** `node`, given where `type` is asked for, held to each call `type`
   *  is. */
  private hold(
    type: ts.Type | undefined, node: ts.FunctionLikeDeclaration, met: Set<Call>,
  ): void {
    for (const call of this.callsOf(type)) {
      met.add(call);
      this.agree(call, node);
    }
  }

  private agree(call: Call, node: ts.FunctionLikeDeclaration): void {
    const text = (given: Argument[]) => given.map(({ name, loose }) =>
      loose === null ? name : `${name} (${loose})`).join(", ");
    const given = text(argumentsOf(node.parameters));
    if (given === text(call.arguments)) return;
    this.surface.refused.push(
      `${call.object}.${call.method} is declared to take (${text(call.arguments)}) ` +
      `(${call.at}), and the function behind it takes (${given}) (${this.at(node)})`);
  }

  /** The compiler's own errors in the SDK's source. */
  errors(): void {
    for (const file of this.program.getSourceFiles()) {
      if (!file.fileName.startsWith(this.source)) continue;
      for (const found of [
        ...this.program.getSyntacticDiagnostics(file), ...this.program.getSemanticDiagnostics(file),
      ]) {
        const { line } = file.getLineAndCharacterOfPosition(found.start ?? 0);
        this.surface.refused.push(
          `${relative(this.root, file.fileName)}:${line + 1}: ` +
          ts.flattenDiagnosticMessageText(found.messageText, " "));
      }
    }
  }
}

export async function tsSurface(root: string, overlay: Overlay = new Map()): Promise<Surface> {
  const directory = join(root, "packages/ts");
  const source = join(directory, "src");
  const config = ts.getParsedCommandLineOfConfigFile(join(directory, "tsconfig.json"), {}, {
    ...ts.sys, onUnRecoverableConfigFileDiagnostic: (found) => {
      throw new Error(ts.flattenDiagnosticMessageText(found.messageText, " "));
    },
  })!;
  const host = ts.createCompilerHost(config.options);
  const read = host.readFile;
  host.readFile = (path) => overlay.get(path) ?? read(path);
  host.getSourceFile = (path, options) => {
    const text = host.readFile(path);
    return text === undefined ? undefined : ts.createSourceFile(path, text, options, true);
  };
  const program = ts.createProgram(config.fileNames, config.options, host);
  const index = program.getSourceFile(join(source, "index.ts"));
  if (index === undefined) throw new Error(`no ${join(source, "index.ts")}`);

  const reader = new Reader(root, source + "/", program);
  reader.exports(index);
  reader.implementations();
  reader.errors();
  if (overlay.size === 0) await objectsCheck(source, reader.surface);
  return reader.surface;
}

/** The objects as the SDK makes them: their methods are the declared
 *  ones, and count the declared parameters. */
async function objectsCheck(source: string, surface: Surface): Promise<void> {
  const load = (file: string) => {
    if (!existsSync(join(source, file))) throw new Error(`no ${join(source, file)}`);
    return import(pathToFileURL(join(source, file)).href);
  };
  const { pageMake } = await load("items.ts");
  const { capturePrefetch } = await load("prefetch_capture.ts");
  const { HandlerRandom } = await load("random.ts");
  let prefetch_db: any = null;
  capturePrefetch((_ctx: unknown, db: unknown) => { prefetch_db = db; return {}; }, {}, []);
  const made: Record<string, any> = {
    page: pageMake(), prefetch_db, functions: await load("index.ts"),
  };
  made.pack = made.functions.pack;
  for (const [object, given] of Object.entries(made)) {
    const declared = surface.calls.filter((call) => call.object === object);
    for (const [name, member] of Object.entries(given)) {
      if (typeof member !== "function") continue;
      if (declared.some((call) => call.method === snake(name))) continue;
      surface.refused.push(`${object}.${name} is on the object, and no type declares it`);
    }
    for (const call of declared) count(surface, call, given);
  }
  // Not listed by their keys: a random is a class of the SDK's with
  // more on it than a developer is told of, and the others have any name.
  const random = new HandlerRandom();
  for (const call of surface.calls.filter(({ object }) => object === "random")) {
    count(surface, call, random);
  }
  for (const name of Object.keys(values)) {
    const [call] = surface.calls.filter(({ object }) => object === name);
    if (call !== undefined) count(surface, { ...call, method: "any_name" }, made.functions[name]);
  }
}

function count(surface: Surface, call: Call, given: any): void {
  const camel = call.method.replace(/_([a-z])/g, (_, letter: string) => letter.toUpperCase());
  const length = given[camel]?.length;
  if (length === call.arguments.length) return;
  surface.refused.push(
    `${call.object}.${call.method} is declared to take ${call.arguments.length} argument(s), ` +
    `and the function on the object ${length === undefined ? "is not there" : `counts ${length}`}`);
}
