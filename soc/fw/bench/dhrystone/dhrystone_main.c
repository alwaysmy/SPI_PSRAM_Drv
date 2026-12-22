// See LICENSE for license details.

/******************************************************************************
*
* @file dhrystone_main.c: Dhrystone
*
* @brief The Dhrystone example (dhrystone directory) is a classic benchmark for 
*        testing CPU performance. 
*
******************************************************************************/
#pragma GCC optimize ("no-inline")

#include "dhrystone.h"

#define debug_printf(str, ...) do {} while (0)

/* Global Variables: */
static Rec_Type Rec_Glob_1, Rec_Glob_2;
Rec_Pointer     Ptr_Glob,
                Next_Ptr_Glob;
int             Int_Glob;
Boolean         Bool_Glob;
char            Ch_1_Glob,
                Ch_2_Glob;
int             Arr_1_Glob [50];
int             Arr_2_Glob [50] [50];

Enumeration     Func_1 ();
  /* forward declaration necessary since Enumeration may not simply be int */
int             Proc_1 ();
int             Proc_2 ();
int             Proc_3 ();
int             Proc_4 ();
int             Proc_5 ();
int             Proc_6 ();
int             Proc_7 ();
int             Proc_8 ();
Boolean         Func_2 ();

#ifndef REG
        Boolean Reg = false;
#define REG
        /* REG becomes defined as empty */
        /* i.e. no register variables   */
#else
        Boolean Reg = true;
#undef REG
#define REG register
#endif

Boolean        Done;

uint64_t        Begin_Time,
                End_Time,
                User_Time;
uint64_t        Begin_Inst,
                End_Inst;

/* end of variables for time measurement */


void run_dhrystone_bench (void)
/*****/
  /* main program, corresponds to procedures        */
  /* Main and Proc_0 in the Ada version             */
{
        One_Fifty       Int_1_Loc;
  REG   One_Fifty       Int_2_Loc;
        One_Fifty       Int_3_Loc;
  REG   char            Ch_Index;
        Enumeration     Enum_Loc;
        Str_30          Str_1_Loc;
        Str_30          Str_2_Loc;
  REG   int             Run_Index;
  REG   int             Number_Of_Runs;

  /* Arguments */
  Number_Of_Runs = NUMBER_OF_RUNS;

  soc_printf("\n=== [BENCH] Dhrystone 2.1 (Code+Data in PSRAM @ %u MHz, no-inline) ===\n",
             (uint32_t)SYS_CLK_MHZ);

  memset(&Rec_Glob_1, 0, sizeof(Rec_Type));
  memset(&Rec_Glob_2, 0, sizeof(Rec_Type));
  Next_Ptr_Glob = &Rec_Glob_1;
  Ptr_Glob = &Rec_Glob_2;

  Ptr_Glob->Ptr_Comp                    = Next_Ptr_Glob;
  Ptr_Glob->Discr                       = Ident_1;
  Ptr_Glob->variant.var_1.Enum_Comp     = Ident_3;
  Ptr_Glob->variant.var_1.Int_Comp      = 40;
  strcpy (Ptr_Glob->variant.var_1.Str_Comp,
          "DHRYSTONE PROGRAM, SOME STRING");
  strcpy (Str_1_Loc, "DHRYSTONE PROGRAM, 1'ST STRING");

  Arr_2_Glob [8][7] = 10;

  Done = false;
  while (!Done) {
    soc_printf("Running %d Dhrystone iterations...\n", Number_Of_Runs);

    /***************/
    /* Start timer */
    /***************/

    Start_Timer();

    for (Run_Index = 1; Run_Index <= Number_Of_Runs; ++Run_Index)
    {
      Proc_5();
      Proc_4();
    /* Ch_1_Glob == 'A', Ch_2_Glob == 'B', Bool_Glob == true */
      Int_1_Loc = 2;
      Int_2_Loc = 3;
      strcpy (Str_2_Loc, "DHRYSTONE PROGRAM, 2'ND STRING");
      Enum_Loc = Ident_2;
      Bool_Glob = ! Func_2 (Str_1_Loc, Str_2_Loc);
    /* Bool_Glob == 1 */
      while (Int_1_Loc < Int_2_Loc)  /* loop body executed once */
      {
    Int_3_Loc = 5 * Int_1_Loc - Int_2_Loc;
      /* Int_3_Loc == 7 */
    Proc_7 (Int_1_Loc, Int_2_Loc, &Int_3_Loc);
      /* Int_3_Loc == 7 */
    Int_1_Loc += 1;
      } /* while */
    /* Int_1_Loc == 3, Int_2_Loc == 3, Int_3_Loc == 7 */
      Proc_8 (Arr_1_Glob, Arr_2_Glob, Int_1_Loc, Int_3_Loc);
    /* Int_Glob == 5 */
      Proc_1 (Ptr_Glob);
      for (Ch_Index = 'A'; Ch_Index <= Ch_2_Glob; ++Ch_Index)
                   /* loop body executed twice */
      {
    if (Enum_Loc == Func_1 (Ch_Index, 'C'))
        /* then, not executed */
      {
      Proc_6 (Ident_1, &Enum_Loc);
      strcpy (Str_2_Loc, "DHRYSTONE PROGRAM, 3'RD STRING");
      Int_2_Loc = Run_Index;
      Int_Glob = Run_Index;
      }
      }
    /* Int_1_Loc == 3, Int_2_Loc == 3, Int_3_Loc == 7 */
      Int_2_Loc = Int_2_Loc * Int_1_Loc;
      Int_1_Loc = Int_2_Loc / Int_3_Loc;
      Int_2_Loc = 7 * (Int_2_Loc - Int_3_Loc) - Int_1_Loc;
    /* Int_1_Loc == 1, Int_2_Loc == 13, Int_3_Loc == 7 */
      Proc_2 (&Int_1_Loc);
    /* Int_1_Loc == 5 */

    } /* loop "for Run_Index" */

    /**************/
    /* Stop timer */
    /**************/

    Stop_Timer();

    User_Time = End_Time - Begin_Time;

    if (User_Time < Too_Small_Time)
    {
      soc_printf("Measured time too small, scaling runs x10...\n");
      Number_Of_Runs = Number_Of_Runs * 10;
    } else Done = true;
  }

  /* Verify Dhrystone 2.1 invariants */
  int err = 0;
  if (Int_Glob != 5) err++;
  if (Bool_Glob != 1) err++;
  if (Ch_1_Glob != 'A') err++;
  if (Ch_2_Glob != 'B') err++;
  if (Arr_1_Glob[8] != 7) err++;
  if (Arr_2_Glob[8][7] != Number_Of_Runs + 10) err++;
  if (Ptr_Glob->Discr != 0) err++;
  if (Ptr_Glob->variant.var_1.Enum_Comp != 2) err++;
  if (Ptr_Glob->variant.var_1.Int_Comp != 17) err++;
  if (strcmp(Ptr_Glob->variant.var_1.Str_Comp, "DHRYSTONE PROGRAM, SOME STRING") != 0) err++;
  if (Next_Ptr_Glob->Discr != 0) err++;
  if (Next_Ptr_Glob->variant.var_1.Enum_Comp != 1) err++;
  if (Next_Ptr_Glob->variant.var_1.Int_Comp != 18) err++;
  if (strcmp(Next_Ptr_Glob->variant.var_1.Str_Comp, "DHRYSTONE PROGRAM, SOME STRING") != 0) err++;
  if (Int_1_Loc != 5 || Int_2_Loc != 13 || Int_3_Loc != 7 || Enum_Loc != 1) err++;
  if (strcmp(Str_1_Loc, "DHRYSTONE PROGRAM, 1'ST STRING") != 0) err++;
  if (strcmp(Str_2_Loc, "DHRYSTONE PROGRAM, 2'ND STRING") != 0) err++;

  uint64_t cyc = User_Time;
  uint64_t ins = End_Inst - Begin_Inst;
  uint64_t runs = (uint64_t)Number_Of_Runs;
  uint64_t dhry_per_sec = udiv64(runs * HZ, cyc);
  uint64_t dmips_x100   = udiv64(dhry_per_sec * 100ULL, 1757ULL);
  uint64_t dmips_mhz_x100 = udiv64(dmips_x100, SYS_CLK_MHZ);
  uint64_t secs_x100    = udiv64(cyc * 100ULL, HZ);
  uint64_t ipc_x100     = udiv64(ins * 100ULL, cyc);

  soc_printf("Dhrystone Verify : %s (errs=%d)\n", err == 0 ? "PASS" : "FAIL", err);
  soc_printf("Dhrystones/Sec   : %llu\n", (unsigned long long)dhry_per_sec);
  soc_printf("DMIPS            : "); print_fixed2(dmips_x100);
  soc_printf(" DMIPS ("); print_fixed2(dmips_mhz_x100);
  soc_printf(" DMIPS/MHz)\n");
  soc_printf("Elapsed          : "); print_fixed2(secs_x100);
  soc_printf(" s | cycles=%llu | instret=%llu | IPC=",
             (unsigned long long)cyc, (unsigned long long)ins);
  print_fixed2(ipc_x100);
  soc_printf("\n");
}


Proc_1 (Ptr_Val_Par)
/******************/

REG Rec_Pointer Ptr_Val_Par;
    /* executed once */
{
  REG Rec_Pointer Next_Record = Ptr_Val_Par->Ptr_Comp;
                                        /* == Ptr_Glob_Next */
  /* Local variable, initialized with Ptr_Val_Par->Ptr_Comp,    */
  /* corresponds to "rename" in Ada, "with" in Pascal           */

  structassign (*Ptr_Val_Par->Ptr_Comp, *Ptr_Glob);
  Ptr_Val_Par->variant.var_1.Int_Comp = 5;
  Next_Record->variant.var_1.Int_Comp
        = Ptr_Val_Par->variant.var_1.Int_Comp;
  Next_Record->Ptr_Comp = Ptr_Val_Par->Ptr_Comp;
  Proc_3 (&Next_Record->Ptr_Comp);
    /* Ptr_Val_Par->Ptr_Comp->Ptr_Comp
                        == Ptr_Glob->Ptr_Comp */
  if (Next_Record->Discr == Ident_1)
    /* then, executed */
  {
    Next_Record->variant.var_1.Int_Comp = 6;
    Proc_6 (Ptr_Val_Par->variant.var_1.Enum_Comp,
           &Next_Record->variant.var_1.Enum_Comp);
    Next_Record->Ptr_Comp = Ptr_Glob->Ptr_Comp;
    Proc_7 (Next_Record->variant.var_1.Int_Comp, 10,
           &Next_Record->variant.var_1.Int_Comp);
  }
  else /* not executed */
    structassign (*Ptr_Val_Par, *Ptr_Val_Par->Ptr_Comp);
} /* Proc_1 */


Proc_2 (Int_Par_Ref)
/******************/
    /* executed once */
    /* *Int_Par_Ref == 1, becomes 4 */

One_Fifty   *Int_Par_Ref;
{
  One_Fifty  Int_Loc;
  Enumeration   Enum_Loc;

  Int_Loc = *Int_Par_Ref + 10;
  do /* executed once */
    if (Ch_1_Glob == 'A')
      /* then, executed */
    {
      Int_Loc -= 1;
      *Int_Par_Ref = Int_Loc - Int_Glob;
      Enum_Loc = Ident_1;
    } /* if */
  while (Enum_Loc != Ident_1); /* true */
} /* Proc_2 */


Proc_3 (Ptr_Ref_Par)
/******************/
    /* executed once */
    /* Ptr_Ref_Par becomes Ptr_Glob */

Rec_Pointer *Ptr_Ref_Par;

{
  if (Ptr_Glob != Null)
    /* then, executed */
    *Ptr_Ref_Par = Ptr_Glob->Ptr_Comp;
  Proc_7 (10, Int_Glob, &Ptr_Glob->variant.var_1.Int_Comp);
} /* Proc_3 */


Proc_4 () /* without parameters */
/*******/
    /* executed once */
{
  Boolean Bool_Loc;

  Bool_Loc = Ch_1_Glob == 'A';
  Bool_Glob = Bool_Loc | Bool_Glob;
  Ch_2_Glob = 'B';
} /* Proc_4 */


Proc_5 () /* without parameters */
/*******/
    /* executed once */
{
  Ch_1_Glob = 'A';
  Bool_Glob = false;
} /* Proc_5 */
