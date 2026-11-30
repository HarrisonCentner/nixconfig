{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Concurrent.Async (concurrently)
import Control.Monad (unless, when)
import Data.Aeson (eitherDecode)
import qualified Data.ByteString.Lazy.Char8 as BL
import Data.Foldable (for_)
import Data.List (isSuffixOf)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Options.Applicative as Opt
import System.Exit (ExitCode (ExitFailure, ExitSuccess), die, exitSuccess, exitWith)
import System.FilePath (takeFileName)
import System.Process (rawSystem, readProcessWithExitCode)

data Options = Options
    { baseRevset :: String
    , dryRun :: Bool
    }

optionsParser :: Opt.Parser Options
optionsParser =
    Options
        <$> Opt.strOption
            ( Opt.long "base"
                <> Opt.metavar "REVSET"
                <> Opt.value "@-"
                <> Opt.showDefault
                <> Opt.help "jj revision to compare the working copy against"
            )
        <*> Opt.switch
            ( Opt.long "dry-run"
                <> Opt.help "List what would be built without building it"
            )

-- | Root label ("host:rwzfs", "check:statix") to derivation path, or Nothing if it does not evaluate.
type Roots = Map.Map String (Maybe FilePath)

capture :: String -> [String] -> IO String
capture cmd args = do
    (code, out, err) <- readProcessWithExitCode cmd args ""
    case code of
        ExitSuccess -> pure out
        ExitFailure _ -> die (unwords (cmd : args) ++ " failed:\n" ++ err)

rootsExpr :: String -> String
rootsExpr flakeRef =
    unwords
        [ "let"
        , "flake = builtins.getFlake " ++ show flakeRef ++ ";"
        , "system = builtins.currentSystem;"
        , "try = value: let result = builtins.tryEval value; in if result.success then result.value else null;"
        , "drvPaths = builtins.mapAttrs (_: drv: try drv.drvPath);"
        , "native = host: (try host.config.nixpkgs.hostPlatform.system) == system;"
        , "hosts = builtins.mapAttrs (_: host: if native host then host else null) (flake.nixosConfigurations or { });"
        , "in {"
        , "host = builtins.mapAttrs (_: host: try host.config.system.build.toplevel.drvPath) (builtins.removeAttrs hosts (builtins.filter (name: hosts.${name} == null) (builtins.attrNames hosts)));"
        , "check = drvPaths (flake.checks.${system} or { });"
        , "package = drvPaths (flake.packages.${system} or { });"
        , "}"
        ]

evalRoots :: String -> IO Roots
evalRoots flakeRef = do
    out <- capture "nix" ["eval", "--impure", "--json", "--expr", rootsExpr flakeRef]
    grouped <- either die pure (eitherDecode (BL.pack out)) :: IO (Map.Map String Roots)
    pure $
        Map.fromList
            [ (kind ++ ":" ++ name, drv)
            | (kind, roots) <- Map.toList grouped
            , (name, drv) <- Map.toList roots
            ]

-- | Every derivation in the build closure of the given ones, by store basename.
drvClosure :: [FilePath] -> IO (Set.Set FilePath)
drvClosure [] = pure Set.empty
drvClosure drvs = do
    out <- capture "nix-store" ("--query" : "--requisites" : drvs)
    pure (Set.fromList (map takeFileName (filter (".drv" `isSuffixOf`) (lines out))))

-- | Direct input derivations of each given derivation, by store basename.
inputDrvs :: [FilePath] -> IO (Map.Map FilePath (Set.Set FilePath))
inputDrvs drvs =
    Map.fromList <$> traverse references drvs
  where
    -- one query per derivation: a single call would merge their references
    references drv = do
        out <- capture "nix-store" ["--query", "--references", "/nix/store/" ++ drv]
        pure (drv, Set.fromList (map takeFileName (filter (".drv" `isSuffixOf`) (lines out))))

main :: IO ()
main = do
    opts <-
        Opt.execParser
            ( Opt.info
                (optionsParser Opt.<**> Opt.helper)
                (Opt.progDesc "Build only the derivations where a change to this flake first takes effect")
            )
    -- any jj command snapshots the working copy, which is what makes new files visible to nix
    repo <- filter (/= '\n') <$> capture "jj" ["root"]
    baseCommits <- lines <$> capture "jj" ["log", "--no-graph", "-r", baseRevset opts, "-T", "commit_id ++ \"\\n\""]
    baseCommit <- case baseCommits of
        [commit] -> pure commit
        _ -> die ("--base must resolve to exactly one revision, got " ++ show (length baseCommits))
    let workingRef = "git+file://" ++ repo
        baseRef = workingRef ++ "?rev=" ++ baseCommit

    putStrLn ("comparing working copy against " ++ take 12 baseCommit)
    (baseRoots, workingRoots) <- concurrently (evalRoots baseRef) (evalRoots workingRef)

    let (broken, evaluated) = Map.mapEither (maybe (Left ()) Right) workingRoots
        evaluatedBase = Map.mapMaybe id baseRoots
        -- a root that fails at the base too is not this change's doing
        (stillBroken, newlyBroken) = Map.partitionWithKey (\root () -> Map.lookup root baseRoots == Just Nothing) broken
        changedRoots = Map.differenceWith (\new old -> if new == old then Nothing else Just new) evaluated evaluatedBase
    unless (Map.null stillBroken) $
        putStrLn ("skipping roots that do not evaluate at the base either: " ++ unwords (Map.keys stillBroken))
    unless (Map.null newlyBroken) $
        die ("no longer evaluates: " ++ unwords (Map.keys newlyBroken))
    when (Map.null changedRoots) $ do
        putStrLn "no host, check or package derivation changed"
        exitSuccess

    baseClosure <- drvClosure (Map.elems evaluatedBase)
    workingClosure <- drvClosure (Map.elems changedRoots)
    let changed = workingClosure `Set.difference` baseClosure
    inputs <- inputDrvs (Set.toList changed)
    let origins =
            [ drv
            | drv <- Set.toList changed
            , Set.null (Map.findWithDefault Set.empty drv inputs `Set.intersection` changed)
            ]

    putStrLn ("changed roots: " ++ unwords (Map.keys changedRoots))
    putStrLn (show (Set.size changed) ++ " derivations changed; " ++ show (length origins) ++ " have no changed input:")
    for_ origins $ \drv -> putStrLn ("  " ++ drop 33 drv)

    unless (dryRun opts) $ do
        code <- rawSystem "nix" ("build" : "--no-link" : "--keep-going" : map (\drv -> "/nix/store/" ++ drv ++ "^*") origins)
        exitWith code
