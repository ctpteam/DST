# *************************************************************************************
# BEST PRACTICE TEMPLATE
# Danish register research with targets + DuckDB + Parquet
# 
# The current pipeline can surve as a template for initial data management. For
# real use it is best to copy the many functions to a function folder - so that 
# only very short pieces of management is directly in the pipeline.
#
# The conversion from SAS to parquet was harassed by SAS having a range of possibiliteis
# for dates/datetimes. As a result long sequences of similar datasets may have conflicting
# values - and whens these are combined to a single dataset the overall result may be
# NA.  A workaround for this is not to claims dates as dates but as character, so 
# the sql for "foed_dag," could be changed to "CAST(foed_dag AS VARCHAR) AS foed_dag,"
# It is even better to handle the situation directly with duckdb as shown below for getting
# foed_dato from "bef".  the SQL is shaped to scan for several date formats and with 
# addition of "union_by_name" it is made possible to handle files not formatted identically:
# parquet_scan('{bef_files}', union_by_name := true)
#*************************************************************************************
#
# Main principles
# DUCKDB with SQL is the principal program to interrogate parquet files. 
# Place all large chunks of data management in separate functions as shown
# below, but for practical use copies to a function folder.
#
# The suggested pipeline is prepared to move between windows and linux server
# where the main change is a different directory naming sequence - therefore the
# first target "dirstart"
#
# When changin the function to your needs, not that the AI tool provided by DST
# is very good at formulating sql-statements and similar
#
# For several members of the pipeline the number of individuals used in analyses
# are changed by selecting random samples.
# *************************************************************************************

library(targets)
library(data.table)
library(DBI)
library(duckdb)
library(glue)
library(heaven)
library(dplyr)
library(arrow)

# Set project working directory here if needed.
setwd("Z:/Workdata/703740/christianTorp-Pedersen/Skeleton")

tar_option_set(
  packages = c(
    "data.table", "DBI", "duckdb", "glue", "heaven", "arrow","dplyr"
  )
)
# Threads for duckdb - not much value of increasing above 5
DUCKDB_THREADS <- 5L
# Starting part of data directory. Having it as a variable outside the pipeline
# should prevent the pipieline from running all over when switching server to
# Linux, but pointing at the same raw data
dirstart <- "Z:/Workdata/703740/CaecilieStillingDenholt/Datamanager/Update 04082026/output"

# =============================================================================
# Helper function - Should be moved to a R-file for project use
# =============================================================================

# open_duckdb <- function(threads = DUCKDB_THREADS) {
#   # Setting threads in config makes the intention explicit at connection creation.
#   # PRAGMA is repeated as a safeguard for older code paths and for readability.
#   con <- DBI::dbConnect(
#     duckdb::duckdb(),
#     dbdir = ":memory:",
#     config = list(threads = as.character(threads))
#   )
#   DBI::dbExecute(con, glue("PRAGMA threads={as.integer(threads)}"))
#   con
# }

# =============================================================================
# POP
# The coding below shows how to derive a population that enters when first
# observed in fain/bef and leaves when they first leave/censor/die
# This particular population is only relevant for a cohort study requiring
# this.  If the object is to examine trends year by year, a population of this
# type is not useful. 
#
# For the example the following pnrlist takes a random sample of 100000 individuals
# =============================================================================
fpop <- function(dirstart,DUCKDB_THREADS){
  #con <- open_duckdb(threads = DUCKDB_THREADS)
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  # FAIN files: 1980-1984.  We read each directory dataset and add reference date
  # from the filename.
  
  fain_files <- paste0(dirstart,'/Grunddata/population/fain*.parquet/*.parquet')
    sql <-  glue("        
                  SELECT         
                  pnr AS pnr,          
                  koen AS koen, 
                  regexp_extract(filename, 'fain([0-9]{{4}})',1)::INTEGER AS referencetid
                  FROM parquet_scan('{fain_files}',filename:=true)        
                  WHERE pnr IS NOT NULL AND pnr <> ''        
                ")
    fain <- DBI::dbGetQuery(con, sql) |> as.data.table()
  fain[,referencetid:=as.Date(paste0(referencetid,'-12-31'))]
  
  # BEF files: 1985 onwards.  BEF already contains referencetid.
  #con <- open_duckdb(threads = DUCKDB_THREADS)
  bef_files <- paste0(dirstart,'/Grunddata/population/bef*.parquet/*.parquet')
  # Note the sequential try_cast statements. This solves a problem when parquet chunks 
  # are not formatted the same way - in  this case there are precausions in case dates
  # are classical SAS dates, date-times or Danish date formatting. 
  
    sql <- glue("        
                  SELECT       
                  pnr AS pnr,   
                  koen AS koen,    
                  referencetid AS referencetid,
                  coalesce(
                   try_cast(foed_dag AS DATE),
                   try_strptime(trim(CAST(foed_dag AS VARCHAR)), '%d/%m/%Y'),
                   try_strptime(trim(CAST(foed_dag AS VARCHAR)), '%d-%m-%Y')
                  )::DATE AS foed_dag 
                  FROM parquet_scan('{bef_files}', union_by_name := true)      
                  WHERE pnr IS NOT NULL AND pnr <> ''      
                ")
    bef <- DBI::dbGetQuery(con, sql) |> as.data.table()
  bef[,referencetid:=as.Date(referencetid)]
  
  dat <- rbindlist(list(fain, bef), fill = TRUE)
  names(dat) <- tolower(names(dat))
  dat <- dat[pnr != ""]
  
  # t_person supplies birth date.  
  # the needed columns.
  t_person_files <- paste0(dirstart,'/Grunddata/population/t_person*.parquet/*.parquet')
  sql <-           glue("      
                         SELECT        
                         v_pnr AS pnr,        
                         d_foddato AS foed_dag_person      
                         FROM parquet_scan('{t_person_files}')      
                         WHERE v_pnr IS NOT NULL AND v_pnr <> ''      
                        ")
  t_person <- DBI::dbGetQuery(con, sql) |> as.data.table()
  
  dat <- merge(dat, t_person, by = "pnr", all.x = TRUE)
  
  setkeyv(dat, c("pnr", "referencetid"))
  
  # Define first continuous period of presence in the population registers.
  dat[, dist := fifelse(data.table::year(referencetid) > 2007, 95, 370)]
  dat[pnr == shift(pnr) & (referencetid - shift(referencetid) > dist), pause := 1]
  dat[, pause := nafill(pause, type = "locf"), by = "pnr"]
  dat <- dat[is.na(pause)]
  
  dat <- dat[, .(
    foed_dag = foed_dag[1],
    foed_dag_person = foed_dag_person[1],
    koen = koen[1],
    inn = referencetid[1],
    out = referencetid[.N]
  ), by = "pnr"]
  
  # Emigration after leaving BEF/FAIN.
  vnds_files <- paste0(dirstart,'/Grunddata/population/vnds2024.parquet/*.parquet')
  sql <-       glue("
                     SELECT        
                     pnr,        
                     haend_dato     
                     FROM parquet_scan('{vnds_files}')      
                     WHERE indud_kode = 'U'      
                    ")
  vnds <- DBI::dbGetQuery(con, sql) |> as.data.table()
  names(vnds) <- tolower(names(vnds))
  vnds[, haend_dato := as.Date(haend_dato)]
  vnds <- merge(vnds, dat[, .(pnr, out)], by = "pnr", all.x = FALSE)
  vnds <- vnds[haend_dato > out, .(pnr, haend_dato)]
  setkeyv(vnds, c("pnr", "haend_dato"))
  vnds <- vnds[, .SD[1], by = "pnr"]
  
  # Death date.
    death_files <- paste0(dirstart,'/Grunddata/death/dod.parquet/*.parquet')
  sql <-        glue("
                      SELECT        
                      pnr AS pnr,        
                      doddato AS doddato,      
                      FROM parquet_scan('{death_files}')      
                      WHERE pnr IS NOT NULL AND pnr <> ''      
                    ")
  death <- DBI::dbGetQuery(con, sql) |> as.data.table()

  death[, doddato := as.Date(doddato)]
  
  dat <- Reduce(
    function(x, y) merge(x, y, by = "pnr", all.x = TRUE),
    list(dat, vnds, death)
  )
  
  dat[data.table::year(out) > 2007, out := out + 91]
  dat[data.table::year(out) < 2008, out := out + 365]
  dat[doddato < inn, doddato := NA]
  dat[, out := pmin(out, doddato, haend_dato, na.rm = TRUE)]
  dat[is.na(foed_dag) | foed_dag != foed_dag_person, foed_dag := foed_dag_person]
  dat[, foed_dag_person := NULL]
  dat[]
}
# =============================================================================
# fcancer
# =============================================================================
fcancer <- function(dirstart,pnrlist,DUCKDB_THREADS){
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnrlist), temporary = TRUE, overwrite = TRUE)
  files <- paste0(dirstart,'/Grunddata/cancer/tumor_aarlig.parquet/*.parquet')
  sql <-  glue("      
                SELECT c.*      
                FROM parquet_scan('{files}') AS c
                INNER JOIN pnr_filter AS f        
                ON c.pnr = f.pnr
               ")
  
  dat <- DBI::dbGetQuery(con, sql) |> as.data.table()
  names(dat) <- tolower(names(dat))
  dat
}
# =============================================================================
# fdeath
# =============================================================================
fdeath <- function(dirstart,pnrlist,DUCKDB_THREADS){
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnrlist), temporary = TRUE, overwrite = TRUE)
  files <- paste0(dirstart,'/Grunddata/death/dod.parquet/*.parquet')
  sql <-  glue("      
                SELECT c.*      
                FROM parquet_scan('{files}') AS c
                INNER JOIN pnr_filter AS f        
                ON c.pnr = f.pnr
               ")
  
  dat <- DBI::dbGetQuery(con, sql) |> as.data.table()
  names(dat) <- tolower(names(dat))
  dat
}
# =============================================================================
# flab
# =============================================================================
flab <- function(dirstart,pnrlist,DUCKDB_THREADS){
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnrlist), temporary = TRUE, overwrite = TRUE)
  files <- paste0(dirstart, "/Grunddata/laboratory/laboratorieproevesvar.parquet/*.parquet")
  
  sql <- glue("      
                SELECT        
                l.pnr AS pnr,        
                l.analysiscode AS analysiscode,        
                l.samplingdate AS samplingdate,        
                l.samplevalue AS samplevalue  
                FROM parquet_scan('{files}') 
                AS l      INNER JOIN pnr_filter AS f        
                ON l.pnr = f.pnr     
                WHERE l.analysiscode LIKE 'NPU03%'         
                OR l.analysiscode LIKE 'NPU04%'      
               ")
  labdata <- DBI::dbGetQuery(con, sql) |> as.data.table()

  labs <- list(
    potassium = "NPU03230",
    sodium = "NPU03429"
  )
  
  findCondition(
    labdata,
    "analysiscode",
    c("pnr", "samplingdate", "samplevalue"),
    labs,
    match = "start"
  )
}
# =============================================================================
# famiangina
# =============================================================================
famiangina <- function(dirstart,pnrlist,DUCKDB_THREADS){
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  #on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnrlist), temporary = TRUE, overwrite = TRUE)
  files <- paste0(dirstart, '/Grunddata/lpr/diag_indl.parquet/*.parquet')
  # LPR1/2. 
  sql <- glue("      
                      SELECT        
                      d.pnr AS pnr,        
                      d.diag AS diag,        
                      d.inddto AS inddto,        
                      FROM parquet_scan('{files}') AS d      
                      INNER JOIN pnr_filter AS f        
                      ON d.pnr = f.pnr      
                      WHERE d.pattype = '0'        
                      AND (d.diag LIKE 'DI2%' OR d.diag LIKE '41%')      
                     ")
  diag1 <- DBI::dbGetQuery(con, sql) |> as.data.table()
  DBI::dbDisconnect(con, shutdown = TRUE)

  diags <- list(
    ami = c("410", "DI21"),
    angina = c("413", "DI20")
  )
  diag1a <- findCondition(diag1, "diag", c("pnr", "inddto"), diags, match = "start")
  
  # LPR3.  
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnrlist), temporary = TRUE, overwrite = TRUE)
  diagnoser <- paste0(dirstart, '/Grunddata/lpr/diagnoser.parquet/*.parquet')
  kontakter <- paste0(dirstart, '/Grunddata/lpr/kontakter.parquet/*.parquet')
  # Note: duration >12 hours and kontakttype=='ALCA00' replaces pattype==0
  sql <-        glue("      
                      SELECT        
                      k.cpr AS pnr,        
                      d.diagnosekode AS diag,        
                      k.dato_start AS inddto,       
                      FROM parquet_scan('{diagnoser}') AS d      
                      INNER JOIN parquet_scan('{kontakter}') AS k        
                      ON d.dw_ek_kontakt = k.dw_ek_kontakt      
                      INNER JOIN pnr_filter AS f        
                      ON k.cpr = f.pnr      
                      WHERE (d.diagnosekode LIKE 'DI2%'  OR d.diagnosekode LIKE '41%') 
                      AND (epoch(k.dato_slut + k.tidspunkt_slut::TIME)- epoch(k.dato_start + k.tidspunkt_start::TIME)) >= 12*3600
                      AND k.kontakttype='ALCA00'
                     ")
  diag3 <- DBI::dbGetQuery(con, sql) |> as.data.table()
  DBI::dbDisconnect(con, shutdown = TRUE)
  diag3a <- findCondition(diag3, "diag", c("pnr", "inddto"), diags, match = "start")
  
  rbindlist(list(diag1a, diag3a), fill = TRUE)
}
# =============================================================================
# fmedication
# =============================================================================
fmed <- function(dirstart, pnrlist, DUCKDB_THREADS) {
  # --- 1. Random sample of 1 million pnr (set seed for reproducibility) ---
  set.seed(42)
  n_sample <- min(1e6, nrow(pnrlist))
  pnr_sampled <- pnrlist[sample(.N, n_sample)][, .(pnr)]
  
  # --- 2. Connection ---
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnr_sampled),
                    temporary = TRUE, overwrite = TRUE)
  
  # --- 3. Glob restricted to 2011 onward (after 2010) ---
  # 20[1-9][0-9] matches 2010–2099; the SQL filter below excludes 2010 itself.
  files <- paste0(
    dirstart,
    "/Grunddata/medication/lmdb20[1-9][0-9]12*.parquet/*.parquet"
  )
  
  sql <- glue("
                SELECT
                  m.pnr      AS pnr,
                  m.atc      AS atc,
                  m.eksd     AS eksd,
                  m.volume   AS volume,
                  m.packsize AS packsize
                FROM parquet_scan('{files}', filename := true) AS m
                INNER JOIN pnr_filter AS f
                  ON m.pnr = f.pnr
                WHERE (m.atc LIKE 'C03%' OR m.atc LIKE 'C07%')
                  AND regexp_extract(filename, 'lmdb([0-9]{{4}})', 1)::INTEGER > 2010
              ")
  
  dat <- DBI::dbGetQuery(con, sql) |> as.data.table()
  names(dat) <- tolower(names(dat))   # <-- fixed: was tolower(dat)
  
  medications <- list(
    diuretics   = "C03",
    betablocker = "C07"
  )
  
  findCondition(dat, "atc",
                c("pnr", "atc", "eksd", "volume", "packsize"),
                medications, match = "start")
}
# =============================================================================
# fdream
# Read with arrow which handles the selection methods for variables
# =============================================================================
fdream <- function(dirstart,pnrlist,DUCKDB_THREADS){
  # --- 1. Random sample of 1 million pnr (set seed for reproducibility) ---
  set.seed(42)
  n_sample <- min(1e6, nrow(pnrlist))
  pnr_sampled <- pnrlist[sample(.N, n_sample)][, .(pnr)]
  ds <- open_dataset(paste0(dirstart,"/Grunddata/Social/dream202509.parquet"))
  set_cpu_count(20)
  dream <- ds |>
    select(PNR,starts_with("Y_")) |>
    rename(pnr=PNR) |>
    semi_join(pnr_sampled,by="pnr") |>
    collect() 
  
  names(dream) <- tolower(names(dream))
  setDT(dream)
  # The huge example it to big for importDREAM - number of columns*number of rows exeeds limit
  dream <- dream[1:1000]
  importDREAM(dream)
}
# =============================================================================
# feducation
# =============================================================================
feducation <- function(dirstart,pnrlist,DUCKDB_THREADS){
  con <- DBI::dbConnect(
    duckdb::duckdb(),
    dbdir = ":memory:",
    config = list(threads = as.character(DUCKDB_THREADS))
  )
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "pnr_filter", as.data.frame(pnrlist), temporary = TRUE, overwrite = TRUE)
  
  files <- paste0(dirstart,"/Grunddata/social/udda20[12][0-9].parquet/*.parquet")
  sql <- glue("
              SELECT
                u.pnr,
                u.hfaudd,
                regexp_extract(u.filename, 'udda([0-9]{{4}})', 1)::INTEGER AS year
              FROM parquet_scan('{files}',filename:=true) AS u
              INNER JOIN pnr_filter AS f ON u.pnr = f.pnr
             ")
  
  dat <- DBI::dbGetQuery(con, sql) |> as.data.table()
  names(dat) <- tolower(names(dat))
  # Optional study-specific step, if edu_code is available in the project:
  # merge(dat, edu_code, by = "hfaudd", all.x = TRUE)
  dat[]
}
# =============================================================================
# Pipeline
# =============================================================================

targets <- list(
  # ---------------------------------------------------------------------------
  # Population
  # ---------------------------------------------------------------------------
  tar_target(pop,fpop(dirstart,DUCKDB_THREADS)),
  tar_target(
    pnrlist,unique(pop[, .(pnr)])
  ),
  
  # ---------------------------------------------------------------------------
  # Cancer registry
  # ---------------------------------------------------------------------------
  tar_target(cancer, fcancer(dirstart,pnrlist,DUCKDB_THREADS)),
  
  # ---------------------------------------------------------------------------
  # Death
  # ---------------------------------------------------------------------------
  tar_target(death,fdeath(dirstart,pnrlist,DUCKDB_THREADS)),
  
  # ---------------------------------------------------------------------------
  # Laboratory data
  # ---------------------------------------------------------------------------
  # LABKA/laboratory data are usually huge.  The key optimization is to join to the
  # population and filter by analysis code before collect().  Prefer LIKE over regex
  # if the condition is a simple prefix.
  # Reading restircted in the example to NPU03/4 - sodium, potassium
  # ---------------------------------------------------------------------------
  tar_target(lab,flab(dirstart,pnrlist,DUCKDB_THREADS)), 
  
  # ---------------------------------------------------------------------------
  # Hospital diagnoses: LPR1/2 and LPR3
  # ---------------------------------------------------------------------------
  tar_target(amiangina,famiangina(dirstart,pnrlist,DUCKDB_THREADS)), 
  
  # ---------------------------------------------------------------------------
  # Medication
  # ---------------------------------------------------------------------------
  tar_target(med, fmed(dirstart,pnrlist,DUCKDB_THREADS)),
  
  # ---------------------------------------------------------------------------
  # DREAM / social benefits
  # ---------------------------------------------------------------------------
  # DREAM is often wide and then converted to long format with heaven::importDREAM().
  # Select only PNR and DREAM week/month columns before collect().
  # With DREAM the issues is multiple columns and only wanting those that start with
  # "y_". For this task arrow is better
  # ---------------------------------------------------------------------------
  tar_target(dream,fdream(dirstart,pnrlist)),
  
  # ---------------------------------------------------------------------------
  # Education
  # ---------------------------------------------------------------------------
  tar_target(education, feducation(dirstart,pnrlist,DUCKDB_THREADS))
)
